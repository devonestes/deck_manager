package harness;

import java.io.BufferedReader;
import java.io.FileDescriptor;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.util.Random;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import forge.GuiDesktop;
import forge.game.player.Player;
import forge.gui.GuiBase;
import forge.model.FModel;
import forge.util.MyRandom;

/**
 * JSON-lines front end. Requests arrive one per line on stdin and get exactly one reply line on stdout; everything
 * Forge prints goes to stderr. The first line written is {"ok":true,"ready":true} once the card database is loaded.
 *
 * <pre>
 * {"op":"setup","players":[P,P],"active":"user","turn":5,"phase":"UNTAP"|"UPKEEP"|"MAIN1"|...,
 *  "seed":1, "fill_library":20, "filler":"Wastes", "placeholder":"Evermind", "token_set":"BLB"}
 *   P = {"name","life","poison","lands_played","hand":[..],"hidden_hand":n,"library":[top first..],
 *        "fill_library":n,"graveyard":[..],"exile":[..],"auto":false,
 *        "battlefield":["Forest", {"name","tapped","sick","counters":{"P1P1":1},"damage","ref","attached_to",
 *                                  "token":true|"script","set"}]}
 *   turn counts both players' turns. phase UNTAP starts the game in the previous player's cleanup and passes into
 *   the turn, so untap, upkeep triggers and the draw happen. Names Forge doesn't know as cards are looked up as
 *   tokens. auto=true hands all of that player's decisions to Forge's AI.
 * {"op":"state"}                    zones, life, battlefield details, stack, combat, open decision
 * {"op":"actions","player":"user"}  legal actions for the open decision if it is that player's
 * {"op":"apply","actions":[A..]}    stops at the first failing action
 *   A = {"player","do":"play_land"|"cast"|"activate","card",["ability":i],["targets":[..]]}
 *     | {"player","do":"action","id":"&lt;id from actions&gt;"}
 *     | {"player","do":"attack","attackers":["name" | {"card","defender"}]}
 *     | {"player","do":"block","blocks":{"blocker":"attacker"} | [{"blocker","attacker"}]}
 *     | {"do":"pass"} | {"do":"pass_to","phase",["turn"]} | {"do":"end_turn"} | {"do":"resolve"}
 *     | {"player","do":"ai"}   (let Forge's AI answer the open decision)
 *   Actions wait for their moment by passing priority (no attackers, no blocks) but never into the next turn.
 * {"op":"keep","player":"user","first":"user","mulligans":0}
 *                                   would Forge's AI keep the player's hand (mulligans = cards it would bottom)
 * {"op":"quit"}
 * </pre>
 *
 * Protocol v2 (whole games, see {@link Bridge}; "state" then reports on the v2 game, with full information):
 * <pre>
 * {"op":"new_game","seed":S,"players":[{"name":"p0","deck":{"Card":n,..},["profile":"Default"]},{..}],
 *  "first":"p0"|"p1"|"random","handoff":{"p0":[kinds]|["all"],"p1":[..]},
 *  ["max_turns":60],["max_seconds":600],["mc":"off"|"on"|"max"]}
 *   A constructed game as forge sim plays it (20 life, 7 cards, London mulligan, Default AI profile, no Monte
 *   Carlo unless mc). Turn/time limits end the game as a draw. Reply: the first event.
 * event   = {"ok":true,"decision":{"id","player","kind","turn","phase","active","options":[..],"min","max",
 *            "context":{..}},"view":OBS,"auto":[AUTO..]}
 *         | {"ok":true,"game_over":true,"winner":"p0"|null,"turns":n,"reason":"AllOpponentsLost"|..,
 *            "losses":[{"player","loss"}],"auto":[..]}
 *         | {"ok":false,"error":..,"crashed":true,"auto":[..]}   (exception in the game thread)
 * AUTO    = {"player","kind","turn","phase","choice":summary,["forge":true when the runner asked]}
 *           every decision of the kinds below that Forge made on its own, plus reported-only kinds
 *           (order_blockers, number, color, type, binary, pay_unless)
 * {"op":"answer","id":n,"choice":C} | {"op":"answer","id":n,"forge":true}
 *   an invalid choice replies {"ok":false,"error"} and the decision stays open; otherwise the next event
 * {"op":"view","player":"p0"}       -> {"ok":true,"view":OBS} (only while a decision is open or after the game)
 * OBS     = {"turn","phase","active","priority","stack":[{"card","card_id","controller","text"}],
 *            "combat":[{"attacker","name","defender","blockers"}],
 *            "me":{"name","life","poison","lands_played","hand","library_count","graveyard","exile",
 *                  "battlefield","mana_pool"},
 *            "opponent":{"name","life","poison","lands_played","hand_count","library_count","graveyard",
 *                        "exile" (face up only),"battlefield" (face-down cards named "Face-down")}}
 *   card = {"id","name","tapped","sick","power","toughness","damage","counters","attached_to","token",
 *           "controller","types","cmc"}
 * kinds and choices:
 *   mulligan     true (keep) | false                     context {mulligans, on_play}
 *   bottom       [card ids], exactly max of them
 *   priority     option id; 0 = pass. options: play_land / cast / activate (non-mana abilities), each with
 *                "type" land|spell|ability and, for spells and abilities, "instant_speed"; with
 *                optional and additional cost variants as separate options; context.last_failed when the
 *                previous choice could not be played
 *   targets      [ids] (card ids, player names) within min..max   context {source, text, targeting}
 *   attack       [{"attacker":id,"defender":player-name|id}], [] = no attack (defender defaults to the player)
 *   block        [{"blocker":id,"attacker":id}]
 *   choose_cards [ids] within min..max; context.effect = choose|choose_one|sacrifice|destroy|discard|
 *                discard_to_hand_size, context.prompt
 *   scry         {"top":[ids in order],"bottom":[ids]}     surveil {"top":[..],"graveyard":[..]}
 *   mode         [mode indices] within min..max
 *   x_value      integer within min..max (max = mana available)
 *   confirm      true | false   context.what = action:MODE|trigger|payment|replacement ("you may" triggers: trigger)
 *   pay_mana     [{"source":card id,"color":"G",["ability":i]}] or [card id] where the source makes one color;
 *                options: untapped sources with "abilities":[{"ability","colors","amount"}]; context {source,
 *                cost (what is left after floating mana), shards ["G","W/U","1",..]}. The sources must pay
 *                the cost exactly, each one needed. Costs with phyrexian, unset X, 2/color hybrid or snow
 *                shards, offerings and mana conversion are paid by Forge and reported with not_handed_off.
 *                Also asked when the AI casts a spell for a player that hands off pay_mana.
 *   damage_assignment [{"target":blocker id|"player","amount":n}] summing to context.damage; options are
 *                the blockers with "lethal", plus {"id":"player","defender":true} with trample. With
 *                context.ordered, damage goes in blocker order, lethal before the next; the defender gets
 *                damage only after every blocker has lethal. Only asked when there is a choice.
 *   trigger_order [option ids], all of them: the first is put on the stack first (resolves last)
 *   choose_spell option id (one of several spells or abilities an effect offers)
 * </pre>
 */
public final class Main {
    public static void main(String[] args) throws Exception {
        PrintStream out = new PrintStream(new FileOutputStream(FileDescriptor.out), true, StandardCharsets.UTF_8);
        System.setOut(System.err); // Forge logs with System.out; keep stdout for the protocol
        System.setProperty("java.awt.headless", "true");

        GuiBase.setInterface(new GuiDesktop());
        FModel.initialize(null, null);

        Gson gson = new GsonBuilder().serializeNulls().create();
        out.println("{\"ok\":true,\"ready\":true}");

        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        Session session = null;
        Bridge bridge = null;
        boolean bridgeLast = false; // which kind of game "state" reports on
        String line;
        while ((line = in.readLine()) != null) {
            if (line.isBlank()) continue;
            JsonObject reply;
            try {
                JsonObject req = JsonParser.parseString(line).getAsJsonObject();
                String op = Json.str(req, "op", "");
                switch (op) {
                    case "setup" -> {
                        if (session != null) session.close();
                        if (bridge != null) {
                            bridge.close();
                            bridge = null;
                        }
                        bridgeLast = false;
                        if (req.has("seed")) MyRandom.setRandom(new Random(req.get("seed").getAsLong()));
                        session = new Session();
                        reply = session.start(req);
                    }
                    case "new_game" -> {
                        if (bridge != null) bridge.close();
                        if (session != null) {
                            session.close();
                            session = null;
                        }
                        bridge = new Bridge();
                        bridgeLast = true;
                        reply = bridge.start(req);
                    }
                    case "answer" -> reply = bridge == null ? Json.error("no game: send new_game first") : bridge.answer(req);
                    case "view" -> reply = bridge == null ? Json.error("no game: send new_game first") : bridge.view(Json.str(req, "player", ""));
                    case "state" -> {
                        if (bridgeLast && bridge != null) {
                            reply = bridge.state();
                        } else {
                            reply = session == null ? Json.error("no game: send setup first") : session.state();
                        }
                    }
                    case "actions" -> {
                        if (session == null) {
                            reply = Json.error("no game: send setup first");
                        } else {
                            Player p = session.player(Json.str(req, "player", ""));
                            reply = p == null ? Json.error("unknown player") : session.actions(p);
                        }
                    }
                    case "keep" -> {
                        if (session == null) {
                            reply = Json.error("no game: send setup first");
                        } else {
                            Player p = session.player(Json.str(req, "player", "user"));
                            Player first = session.player(Json.str(req, "first", Json.str(req, "player", "user")));
                            reply = p == null || first == null ? Json.error("unknown player")
                                    : session.keepHand(p, first, Json.integer(req, "mulligans", 0));
                        }
                    }
                    case "apply" -> reply = session == null ? Json.error("no game: send setup first")
                            : session.apply(req.getAsJsonArray("actions"));
                    case "quit" -> {
                        if (session != null) session.close();
                        if (bridge != null) bridge.close();
                        out.println("{\"ok\":true}");
                        System.exit(0);
                        return;
                    }
                    default -> reply = Json.error("unknown op '" + op + "'");
                }
            } catch (Exception e) {
                e.printStackTrace();
                reply = Json.error("bad request: " + e);
            }
            out.println(gson.toJson(reply));
        }
        if (session != null) session.close();
        if (bridge != null) bridge.close();
        System.exit(0);
    }
}
