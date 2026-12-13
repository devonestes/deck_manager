package harness;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;

import com.google.common.collect.Multiset;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;

import forge.ai.ComputerUtilAbility;
import forge.ai.ComputerUtilCost;
import forge.deck.Deck;
import forge.game.Game;
import forge.game.GameEntity;
import forge.game.GameRules;
import forge.game.GameState;
import forge.game.GameType;
import forge.game.Match;
import forge.game.card.Card;
import forge.game.card.CounterType;
import forge.game.combat.Combat;
import forge.game.combat.CombatUtil;
import forge.game.phase.PhaseHandler;
import forge.game.phase.PhaseType;
import forge.game.player.Player;
import forge.game.player.RegisteredPlayer;
import forge.game.spellability.SpellAbility;
import forge.game.spellability.SpellAbilityStackInstance;
import forge.game.zone.ZoneType;

/**
 * One game driven by the script. Forge's game loop runs on its own thread (named "Game-..." because Forge decides
 * whether it is on the game thread by the thread's name). Whenever a scripted player has to decide (priority, declare
 * attackers, declare blockers) that thread parks in {@link #park} and runs tasks sent by the request thread until one
 * of them answers the decision. All reads and writes of game state happen on the game thread while it is parked.
 */
final class Session {
    private static final int MAX_STEPS = 2000;
    private static final long WAIT_SECONDS = 600;

    private enum EventType { PARKED, REPLY, FINISHED }
    private record Event(EventType type, JsonObject reply) {}

    /** A task's verdict: either a reply (the decision stays open) or an answer that resumes the game. */
    record Result(boolean resume, Object answer, JsonObject reply) {
        static Result resume(Object answer) { return new Result(true, answer, null); }
        static Result reply(JsonObject reply) { return new Result(false, null, reply); }
    }
    interface Task { Result run(Decision d) throws Exception; }

    /** Thrown on the game thread to end a session; an Error so Forge's catch (Exception) blocks don't swallow it. */
    private static final class Abort extends Error {
        Abort() { super("session aborted", null, false, false); }
    }

    private final BlockingQueue<Task> tasks = new LinkedBlockingQueue<>();
    private final BlockingQueue<Event> events = new LinkedBlockingQueue<>();
    private volatile Decision current;
    private volatile boolean finished;
    private volatile Throwable crash;
    private Thread thread;

    Game game;
    final List<String> names = new ArrayList<>();

    // ------------------------------------------------------------------ lifecycle

    /** Creates the game and starts its thread; returns once the game first waits for the script. */
    JsonObject start(JsonObject req) {
        JsonArray players = req.getAsJsonArray("players");
        if (players == null || players.size() != 2) {
            return Json.error("setup needs exactly two players");
        }
        List<RegisteredPlayer> rps = new ArrayList<>();
        for (JsonElement pe : players) {
            JsonObject pj = pe.getAsJsonObject();
            String name = Json.str(pj, "name", "p" + names.size());
            names.add(name);
            RegisteredPlayer rp = new RegisteredPlayer(new Deck());
            rp.setStartingHand(0);
            rp.setPlayer(new HarnessLobbyPlayer(name, this, Json.bool(pj, "auto", false)));
            rps.add(rp);
        }
        String active = Json.str(req, "active", names.get(0));
        if (!names.contains(active)) {
            return Json.error("active player " + active + " is not one of " + names);
        }
        int turn = Json.integer(req, "turn", 1);
        String phaseName = Json.str(req, "phase", "MAIN1").toUpperCase();
        PhaseType phase;
        try {
            phase = PhaseType.valueOf(phaseName);
        } catch (IllegalArgumentException e) {
            return Json.error("unknown phase " + phaseName);
        }
        // UNTAP means "from the very start of the turn": the game is placed in the previous player's cleanup and
        // passed into this turn, so the untap step, upkeep triggers and the draw all happen for real.
        boolean fromUntap = phase == PhaseType.UNTAP && turn > 1;
        if (phase == PhaseType.UNTAP && !fromUntap) {
            phase = PhaseType.UPKEEP;
        }
        String placedActive = fromUntap ? names.get(1 - names.indexOf(active)) : active;
        List<String> lines;
        try {
            lines = SetupState.lines(req, names, placedActive, fromUntap ? PhaseType.CLEANUP : phase, fromUntap ? turn - 1 : turn);
        } catch (IllegalArgumentException e) {
            return Json.error(e.getMessage());
        }

        GameRules rules = new GameRules(GameType.Puzzle);
        rules.setGamesPerMatch(1);
        Match match = new Match(rules, rps, "harness");
        game = match.createGame();
        game.setNoGUIUser();

        final GameState state = new GameState();
        state.parse(lines);
        thread = new Thread(() -> {
            try {
                match.startGame(game, () -> state.applyToGame(game));
            } catch (Abort a) {
                // session replaced or closed
            } catch (Throwable t) {
                crash = t;
                t.printStackTrace();
            } finally {
                finished = true;
                current = null;
                events.add(new Event(EventType.FINISHED, null));
            }
        }, "Game-harness");
        thread.setDaemon(true);
        thread.start();

        Event e = await();
        if (e.type() != EventType.PARKED) {
            return Json.error("game did not reach a decision after setup: " + gameOverText());
        }
        if (fromUntap) {
            String err = advance(d -> d.turn() >= turn, "start of turn " + turn, -1);
            if (err != null) {
                return Json.error(err);
            }
        }
        JsonObject ok = Json.ok();
        ok.add("decision", decisionJson());
        return ok;
    }

    void close() {
        if (thread == null || finished) {
            return;
        }
        if (current != null) {
            tasks.add(d -> { throw new Abort(); });
        } else {
            thread.interrupt();
        }
        try {
            thread.join(5000);
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        }
    }

    // ------------------------------------------------------------------ game-thread side

    /** Called by a scripted controller on the game thread: waits for the script's answer to this decision. */
    Object park(Decision.Kind kind, Player p, Combat combat) {
        PhaseHandler ph = game.getPhaseHandler();
        Decision d = new Decision(kind, p, combat, ph.getPhase(), ph.getTurn(), ph.getPlayerTurn(), game.getStack().size());
        current = d;
        events.add(new Event(EventType.PARKED, null));
        while (true) {
            Task t;
            try {
                t = tasks.take();
            } catch (InterruptedException e) {
                throw new Abort();
            }
            Result r;
            try {
                r = t.run(d);
            } catch (Abort a) {
                throw a;
            } catch (Throwable ex) {
                ex.printStackTrace();
                r = Result.reply(Json.error("exception: " + ex));
            }
            if (r.resume()) {
                current = null;
                return r.answer();
            }
            events.add(new Event(EventType.REPLY, r.reply()));
        }
    }

    // ------------------------------------------------------------------ request-thread side

    private Event await() {
        try {
            Event e = events.poll(WAIT_SECONDS, TimeUnit.SECONDS);
            if (e == null) {
                return new Event(EventType.REPLY, Json.error("timed out waiting for the game thread"));
            }
            return e;
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            return new Event(EventType.REPLY, Json.error("interrupted"));
        }
    }

    /** Runs f on the game thread while it is parked (or here, once the game is over) and returns its result. */
    JsonObject query(Function<Decision, JsonObject> f) {
        if (finished || current == null) {
            return f.apply(null);
        }
        tasks.add(d -> Result.reply(f.apply(d)));
        Event e = await();
        return e.reply() != null ? e.reply() : Json.error("unexpected game event");
    }

    private Event act(Task t) {
        if (finished || current == null) {
            return new Event(EventType.FINISHED, null);
        }
        tasks.add(t);
        return await();
    }

    private String gameOverText() {
        if (crash != null) {
            return "the game thread crashed: " + crash;
        }
        return "the game is over" + (game.isGameOver() && game.getOutcome() != null && !game.getOutcome().isDraw()
                ? " (" + game.getOutcome().getWinningLobbyPlayer().getName() + " won)" : "");
    }

    Player player(String name) {
        for (Player p : game.getRegisteredPlayers()) {
            if (p.getName().equalsIgnoreCase(name)) {
                return p;
            }
        }
        return null;
    }

    JsonObject decisionJson() {
        Decision d = current;
        return d == null ? null : d.toJson();
    }

    /** Passes the open decision: no spell, no attackers, no blockers. */
    private String passOnce() {
        Event e = act(d -> Result.resume(null));
        if (e.type() == EventType.REPLY) {
            return Json.str(e.reply(), "error", "pass failed");
        }
        return null;
    }

    /**
     * Passes every decision until stop holds. Gives up if the game ends, the turn goes past maxTurn (when not -1), or
     * after MAX_STEPS decisions.
     */
    private String advance(java.util.function.Predicate<Decision> stop, String goal, int maxTurn) {
        for (int i = 0; i < MAX_STEPS; i++) {
            Decision d = current;
            if (d == null) {
                return "could not reach " + goal + ": " + gameOverText();
            }
            if (stop.test(d)) {
                return null;
            }
            if (maxTurn >= 0 && d.turn() > maxTurn) {
                return "could not reach " + goal + ": passed into turn " + d.turn() + " " + d.phase();
            }
            String err = passOnce();
            if (err != null) {
                return err;
            }
        }
        return "could not reach " + goal + " within " + MAX_STEPS + " decisions";
    }

    // ------------------------------------------------------------------ apply

    JsonObject apply(JsonArray actions) {
        JsonArray results = new JsonArray();
        for (int i = 0; i < actions.size(); i++) {
            JsonObject a = actions.get(i).getAsJsonObject();
            String err;
            try {
                err = applyOne(a);
            } catch (RuntimeException ex) {
                ex.printStackTrace();
                err = "exception: " + ex;
            }
            if (err != null) {
                JsonObject fail = Json.error("action " + i + " (" + Json.str(a, "do", "?") + ") failed: " + err);
                fail.addProperty("failed_index", i);
                fail.add("action", a);
                fail.add("results", results);
                fail.add("decision", decisionJson());
                return fail;
            }
            JsonObject r = new JsonObject();
            r.addProperty("i", i);
            r.addProperty("ok", true);
            results.add(r);
        }
        JsonObject ok = Json.ok();
        ok.add("results", results);
        ok.add("decision", decisionJson());
        if (current == null) {
            ok.addProperty("game_over", true);
        }
        return ok;
    }

    private String applyOne(JsonObject a) {
        String op = Json.str(a, "do", "");
        Player p = null;
        if (a.has("player")) {
            p = player(a.get("player").getAsString());
            if (p == null) {
                return "unknown player " + a.get("player").getAsString();
            }
        }
        if (current == null && !op.equals("noop")) {
            return gameOverText();
        }
        switch (op) {
            case "play_land", "cast", "activate", "action":
                if (p == null) {
                    return op + " needs a player";
                }
                return play(p, a, op);
            case "attack":
                if (p == null) {
                    return "attack needs a player";
                }
                return attack(p, a);
            case "block":
                if (p == null) {
                    return "block needs a player";
                }
                return block(p, a);
            case "pass": {
                Decision d = current;
                if (p != null && d.player() != p) {
                    return "the open decision is " + d.player().getName() + "'s " + d.kind().name().toLowerCase() + ", not " + p.getName() + "'s";
                }
                return passOnce();
            }
            case "pass_to":
                return passTo(a);
            case "end_turn": {
                int t = current.turn();
                return advance(d -> d.turn() > t, "the next turn", -1);
            }
            case "resolve": {
                int t = current.turn();
                return advance(d -> d.kind() == Decision.Kind.PRIORITY && d.stackSize() == 0, "an empty stack", t);
            }
            case "ai": {
                Decision d = current;
                if (p != null && d.player() != p) {
                    return "the open decision is " + d.player().getName() + "'s, not " + p.getName() + "'s";
                }
                Event e = act(dd -> Result.resume(HarnessController.AI));
                return e.type() == EventType.REPLY ? Json.str(e.reply(), "error", "failed") : null;
            }
            case "noop":
                return null;
            default:
                return "unknown action '" + op + "'";
        }
    }

    private String passTo(JsonObject a) {
        String phaseName = Json.str(a, "phase", "").toUpperCase();
        PhaseType target;
        try {
            target = PhaseType.valueOf(phaseName);
        } catch (IllegalArgumentException e) {
            return "unknown phase '" + phaseName + "'";
        }
        Decision now = current;
        int targetTurn;
        if (a.has("turn")) {
            targetTurn = a.get("turn").getAsInt();
        } else {
            if (now.phase() == target) {
                return null;
            }
            targetTurn = now.phase().ordinal() < target.ordinal() ? now.turn() : now.turn() + 1;
        }
        for (int i = 0; i < MAX_STEPS; i++) {
            Decision d = current;
            if (d == null) {
                return "could not reach " + target + ": " + gameOverText();
            }
            if (d.turn() == targetTurn && d.phase() == target) {
                return null;
            }
            if (d.turn() > targetTurn || (d.turn() == targetTurn && d.phase().ordinal() > target.ordinal())) {
                return "step " + target + " of turn " + targetTurn + " was skipped (no priority there); stopped at " + d.phase() + " of turn " + d.turn();
            }
            String err = passOnce();
            if (err != null) {
                return err;
            }
        }
        return "could not reach " + target;
    }

    // ---- casting, playing lands, activating

    private String play(Player p, JsonObject a, String op) {
        int startTurn = current.turn();
        String last = null;
        for (int i = 0; i < MAX_STEPS; i++) {
            Decision d = current;
            if (d == null) {
                return gameOverText();
            }
            if (d.turn() != startTurn) {
                return "the turn ended before it could be done" + (last != null ? " (last reason: " + last + ")" : "");
            }
            if (op.equals("play_land") && d.active() != p) {
                return "it is " + d.active().getName() + "'s turn, " + p.getName() + " can't play a land";
            }
            if (d.isPriorityOf(p)) {
                Event e = act(dd -> tryPlay(dd, p, a, op));
                if (e.type() == EventType.REPLY) {
                    String code = Json.str(e.reply(), "code", "");
                    last = Json.str(e.reply(), "error", "failed");
                    boolean wait = switch (code) {
                        // sorcery-speed things wait for the stack to resolve, or for a main phase still ahead this turn
                        case "not_playable" -> d.stackSize() > 0
                                || (!d.phase().isMain() && d.phase().ordinal() < PhaseType.MAIN2.ordinal());
                        case "cant_pay" -> d.stackSize() > 0;
                        default -> false;
                    };
                    if (!wait) {
                        return last;
                    }
                } else {
                    HarnessController pc = (HarnessController) p.getController();
                    return pc.lastPlayError;
                }
            }
            String err = passOnce();
            if (err != null) {
                return err;
            }
        }
        return "gave up waiting to " + op;
    }

    private static boolean kindMatches(SpellAbility sa, String op) {
        return switch (op) {
            case "play_land" -> sa.isLandAbility();
            case "cast" -> sa.isSpell();
            case "activate" -> sa.isActivatedAbility() && !sa.isManaAbility();
            default -> !sa.isManaAbility();
        };
    }

    /** Cards a player could act with, in the order a name is looked up: hand first, then the other zones. */
    private List<Card> actionCards(Player p, String op) {
        List<Card> out = new ArrayList<>();
        Set<Card> seen = new HashSet<>();
        List<Card> first = new ArrayList<>();
        if (op.equals("activate")) {
            p.getCardsIn(ZoneType.Battlefield).forEach(first::add);
        } else {
            p.getCardsIn(ZoneType.Hand).forEach(first::add);
        }
        for (Card c : first) {
            if (seen.add(c)) out.add(c);
        }
        boolean fromPlay = op.equals("activate") || op.equals("action");
        for (Card c : ComputerUtilAbility.getAvailableCards(game, p)) {
            if (!fromPlay && c.isInZone(ZoneType.Battlefield)) continue; // nothing on the battlefield is cast or played
            if (seen.add(c)) out.add(c);
        }
        return out;
    }

    static boolean nameMatches(Card c, String name) {
        if (name == null) {
            return false;
        }
        if (c.getName().equalsIgnoreCase(name) || displayName(c).equalsIgnoreCase(name)) {
            return true;
        }
        if (c.getPaperCard() != null && c.getPaperCard().getName().equalsIgnoreCase(name)) {
            return true;
        }
        int sep = name.indexOf(" // ");
        return sep > 0 && nameMatches(c, name.substring(0, sep));
    }

    private static JsonObject decline(String code, String msg) {
        JsonObject o = Json.error(msg);
        o.addProperty("code", code);
        return o;
    }

    /** Game thread: finds the ability the action names, sets its targets and answers the priority decision with it. */
    private Result tryPlay(Decision d, Player p, JsonObject a, String op) {
        SpellAbility chosen = null;
        String why = null;
        if (op.equals("action")) {
            String id = Json.str(a, "id", "");
            if (id.equals("pass")) {
                return Result.resume(null);
            }
            String[] parts = id.split(":");
            Card c;
            int idx;
            try {
                c = game.findById(Integer.parseInt(parts[0]));
                idx = Integer.parseInt(parts[1]);
            } catch (RuntimeException e) {
                return Result.reply(decline("bad_id", "bad action id '" + id + "'"));
            }
            List<SpellAbility> abilities = c == null ? List.of() : listableAbilities(c, p);
            if (idx < 0 || idx >= abilities.size()) {
                return Result.reply(decline("bad_id", "action id '" + id + "' is not available now"));
            }
            chosen = abilities.get(idx);
        } else {
            String name = Json.str(a, "card", null);
            if (name == null) {
                return Result.reply(decline("bad_action", op + " needs a card"));
            }
            List<Card> cards = new ArrayList<>();
            for (Card c : actionCards(p, op)) {
                if (nameMatches(c, name)) cards.add(c);
            }
            if (cards.isEmpty()) {
                String where = op.equals("activate") ? "on " + p.getName() + "'s battlefield" : "in " + p.getName() + "'s hand " + names(p.getCardsIn(ZoneType.Hand));
                return Result.reply(decline("not_found", "no card named '" + name + "' " + where));
            }
            Integer wantIndex = a.has("ability") ? a.get("ability").getAsInt() : null;
            boolean sawUnpayable = false;
            outer:
            for (Card c : cards) {
                List<SpellAbility> all = new ArrayList<>();
                for (SpellAbility sa : c.getAllPossibleAbilities(p, true)) {
                    if (kindMatches(sa, op)) all.add(sa);
                }
                for (int i = 0; i < all.size(); i++) {
                    if (wantIndex != null && wantIndex != i) continue;
                    SpellAbility sa = all.get(i);
                    if (sa.isLandAbility() || ComputerUtilCost.canPayCost(sa, p, false)) {
                        chosen = sa;
                        break outer;
                    }
                    sawUnpayable = true;
                }
            }
            if (chosen == null) {
                if (sawUnpayable) {
                    return Result.reply(decline("cant_pay", p.getName() + " can't pay for " + name + " now"));
                }
                return Result.reply(decline("not_playable", name + " (in " + zones(cards) + ") can't be " + verb(op) + " now (" + d.phase() + ", stack " + d.stackSize()
                        + (op.equals("play_land") ? ", lands played this turn " + p.getLandsPlayedThisTurn() : "") + ")"));
            }
        }
        why = Targets.set(chosen, p, a.has("targets") ? a.getAsJsonArray("targets") : null);
        if (why != null) {
            return Result.reply(decline("targets", why));
        }
        ((HarnessController) p.getController()).lastPlayError = "the play did not happen";
        return Result.resume(chosen);
    }

    private static String zones(List<Card> cards) {
        Set<String> z = new java.util.LinkedHashSet<>();
        for (Card c : cards) z.add(c.getZone() == null ? "?" : c.getZone().getZoneType().name());
        return String.join("/", z);
    }

    private static String verb(String op) {
        return switch (op) {
            case "play_land" -> "played";
            case "cast" -> "cast";
            default -> "activated";
        };
    }

    /** Abilities offered to the script for a card: what Forge says is playable now, minus mana abilities. */
    static List<SpellAbility> listableAbilities(Card c, Player p) {
        List<SpellAbility> out = new ArrayList<>();
        for (SpellAbility sa : c.getAllPossibleAbilities(p, true)) {
            if (!sa.isManaAbility()) out.add(sa);
        }
        return out;
    }

    // ---- combat

    private String attack(Player p, JsonObject a) {
        int startTurn = current.turn();
        for (int i = 0; i < MAX_STEPS; i++) {
            Decision d = current;
            if (d == null) {
                return gameOverText();
            }
            if (d.active() != p) {
                return "it is " + d.active().getName() + "'s turn, " + p.getName() + " can't attack";
            }
            if (d.turn() != startTurn) {
                return "the turn ended before the attack";
            }
            if (d.kind() == Decision.Kind.ATTACK && d.player() == p) {
                Event e = act(dd -> attackTask(dd, p, a));
                return e.type() == EventType.REPLY ? Json.str(e.reply(), "error", "attack failed") : null;
            }
            if (d.phase().ordinal() > PhaseType.COMBAT_DECLARE_ATTACKERS.ordinal()) {
                return "declare attackers went by without an attack decision (no creature able to attack?); now " + d.phase();
            }
            String err = passOnce();
            if (err != null) {
                return err;
            }
        }
        return "gave up waiting for declare attackers";
    }

    private Result attackTask(Decision d, Player p, JsonObject a) {
        Combat combat = d.combat();
        JsonArray specs = a.has("attackers") ? a.getAsJsonArray("attackers") : new JsonArray();
        List<Card> added = new ArrayList<>();
        for (JsonElement s : specs) {
            String name;
            GameEntity defender = null;
            if (s.isJsonObject()) {
                JsonObject so = s.getAsJsonObject();
                name = Json.str(so, "card", null);
                String def = Json.str(so, "defender", null);
                if (def != null) {
                    for (GameEntity ge : combat.getDefenders()) {
                        if (ge.getName().equalsIgnoreCase(def)) defender = ge;
                    }
                    if (defender == null) {
                        undoAttack(combat, added);
                        return Result.reply(Json.error("no defender named " + def));
                    }
                }
            } else {
                name = s.getAsString();
            }
            if (defender == null) {
                defender = defaultDefender(combat, p);
            }
            Card pick = null;
            for (Card c : p.getCreaturesInPlay()) {
                if (nameMatches(c, name) && !combat.isAttacking(c) && CombatUtil.canAttack(c, defender)) {
                    pick = c;
                    break;
                }
            }
            if (pick == null) {
                undoAttack(combat, added);
                return Result.reply(Json.error("no creature named '" + name + "' that can attack " + defender.getName()
                        + " (creatures: " + names(p.getCreaturesInPlay()) + ")"));
            }
            combat.addAttacker(pick, defender);
            added.add(pick);
        }
        if (!CombatUtil.validateAttackers(combat)) {
            undoAttack(combat, added);
            return Result.reply(Json.error("Forge rejects this attack (attack requirements or restrictions)"));
        }
        return Result.resume(null);
    }

    private static GameEntity defaultDefender(Combat combat, Player p) {
        for (GameEntity ge : combat.getDefenders()) {
            if (ge instanceof Player) return ge;
        }
        return p.getSingleOpponent();
    }

    private static void undoAttack(Combat combat, List<Card> added) {
        for (Card c : added) combat.removeFromCombat(c);
    }

    private String block(Player p, JsonObject a) {
        int startTurn = current.turn();
        for (int i = 0; i < MAX_STEPS; i++) {
            Decision d = current;
            if (d == null) {
                return gameOverText();
            }
            if (d.active() == p) {
                return p.getName() + " can't block on their own turn";
            }
            if (d.turn() != startTurn) {
                return "the turn ended before blocks";
            }
            if (d.kind() == Decision.Kind.BLOCK && d.player() == p) {
                Event e = act(dd -> blockTask(dd, p, a));
                return e.type() == EventType.REPLY ? Json.str(e.reply(), "error", "block failed") : null;
            }
            if (d.phase().ordinal() > PhaseType.COMBAT_DECLARE_BLOCKERS.ordinal()) {
                return "declare blockers went by without a block decision for " + p.getName() + " (nobody attacked them?); now " + d.phase();
            }
            String err = passOnce();
            if (err != null) {
                return err;
            }
        }
        return "gave up waiting for declare blockers";
    }

    private Result blockTask(Decision d, Player p, JsonObject a) {
        Combat combat = d.combat();
        List<String[]> pairs = new ArrayList<>();
        JsonElement blocks = a.get("blocks");
        if (blocks != null && blocks.isJsonObject()) {
            for (Map.Entry<String, JsonElement> e : blocks.getAsJsonObject().entrySet()) {
                pairs.add(new String[] {e.getKey(), e.getValue().getAsString()});
            }
        } else if (blocks != null && blocks.isJsonArray()) {
            for (JsonElement e : blocks.getAsJsonArray()) {
                if (e.isJsonArray()) {
                    pairs.add(new String[] {e.getAsJsonArray().get(0).getAsString(), e.getAsJsonArray().get(1).getAsString()});
                } else {
                    JsonObject o = e.getAsJsonObject();
                    pairs.add(new String[] {Json.str(o, "blocker", null), Json.str(o, "attacker", null)});
                }
            }
        }
        List<Card> added = new ArrayList<>();
        for (String[] pair : pairs) {
            Card attacker = null;
            for (Card c : combat.getAttackers()) {
                if (nameMatches(c, pair[1])) {
                    attacker = c;
                    break;
                }
            }
            if (attacker == null) {
                undoBlock(combat, added);
                return Result.reply(Json.error("no attacking creature named '" + pair[1] + "' (attackers: " + names(combat.getAttackers()) + ")"));
            }
            Card blocker = null;
            for (Card c : p.getCreaturesInPlay()) {
                if (nameMatches(c, pair[0]) && !added.contains(c) && CombatUtil.canBlock(attacker, c, combat)) {
                    blocker = c;
                    break;
                }
            }
            if (blocker == null) {
                undoBlock(combat, added);
                return Result.reply(Json.error("no creature named '" + pair[0] + "' that can block " + displayName(attacker)
                        + " (creatures: " + names(p.getCreaturesInPlay()) + ")"));
            }
            combat.addBlocker(attacker, blocker);
            added.add(blocker);
        }
        String err = CombatUtil.validateBlocks(combat, p);
        if (err != null) {
            undoBlock(combat, added);
            return Result.reply(Json.error("Forge rejects these blocks: " + err));
        }
        return Result.resume(null);
    }

    private static void undoBlock(Combat combat, List<Card> added) {
        for (Card c : added) combat.undoBlockingAssignment(c);
    }

    // ------------------------------------------------------------------ actions

    JsonObject actions(Player p) {
        return query(d -> actionsOnGameThread(d, p));
    }

    /**
     * Would Forge's AI keep p's current hand? cardsToReturn is how many cards it would put on the bottom (the
     * number of mulligans taken so far, London rule); first is the player on the play.
     */
    JsonObject keepHand(Player p, Player first, int cardsToReturn) {
        return query(d -> {
            forge.ai.PlayerControllerAi c = (forge.ai.PlayerControllerAi) p.getController();
            JsonObject o = Json.ok();
            o.addProperty("keep", c.mulliganKeepHand(first, cardsToReturn));
            o.addProperty("smart", c.getAi().useSmartMulligan());
            o.addProperty("hand", p.getCardsIn(ZoneType.Hand).size());
            o.addProperty("library", p.getCardsIn(ZoneType.Library).size());
            return o;
        });
    }

    private JsonObject actionsOnGameThread(Decision d, Player p) {
        JsonObject o = Json.ok();
        JsonArray list = new JsonArray();
        o.add("decision", d == null ? null : d.toJson());
        o.add("actions", list);
        if (d == null) {
            o.addProperty("note", "no open decision: " + gameOverText());
            return o;
        }
        if (d.player() != p) {
            o.addProperty("note", "the open decision is " + d.player().getName() + "'s " + d.kind().name().toLowerCase());
            return o;
        }
        switch (d.kind()) {
            case PRIORITY -> {
                JsonObject pass = new JsonObject();
                pass.addProperty("id", "pass");
                pass.addProperty("do", "pass");
                list.add(pass);
                for (Card c : ComputerUtilAbility.getAvailableCards(game, p)) {
                    List<SpellAbility> abilities = listableAbilities(c, p);
                    for (int i = 0; i < abilities.size(); i++) {
                        SpellAbility sa = abilities.get(i);
                        if (!sa.isLandAbility() && !ComputerUtilCost.canPayCost(sa, p, false)) {
                            continue;
                        }
                        JsonObject x = new JsonObject();
                        x.addProperty("id", c.getId() + ":" + i);
                        x.addProperty("do", sa.isLandAbility() ? "play_land" : sa.isSpell() ? "cast" : "activate");
                        x.addProperty("card", displayName(c));
                        x.addProperty("card_id", c.getId());
                        x.addProperty("zone", c.getZone() == null ? null : c.getZone().getZoneType().name());
                        x.addProperty("text", sa.toString());
                        if (sa.getPayCosts() != null && !sa.isLandAbility()) {
                            x.addProperty("cost", sa.getPayCosts().toSimpleString());
                        }
                        x.addProperty("targets", Targets.uses(sa));
                        list.add(x);
                    }
                }
            }
            case ATTACK -> {
                Combat combat = d.combat();
                JsonArray defenders = new JsonArray();
                for (GameEntity ge : combat.getDefenders()) defenders.add(ge.getName());
                o.add("defenders", defenders);
                for (Card c : p.getCreaturesInPlay()) {
                    if (CombatUtil.canAttack(c)) {
                        JsonObject x = new JsonObject();
                        x.addProperty("id", "attack:" + c.getId());
                        x.addProperty("do", "attack");
                        x.addProperty("card", displayName(c));
                        x.addProperty("card_id", c.getId());
                        list.add(x);
                    }
                }
                o.addProperty("note", "answer with one attack action listing any subset of these attackers ([] = no attack)");
            }
            case BLOCK -> {
                Combat combat = d.combat();
                for (Card b : p.getCreaturesInPlay()) {
                    JsonArray can = new JsonArray();
                    for (Card att : combat.getAttackers()) {
                        if (CombatUtil.canBlock(att, b, combat)) can.add(displayName(att) + " #" + att.getId());
                    }
                    if (!can.isEmpty()) {
                        JsonObject x = new JsonObject();
                        x.addProperty("id", "block:" + b.getId());
                        x.addProperty("do", "block");
                        x.addProperty("card", displayName(b));
                        x.addProperty("card_id", b.getId());
                        x.add("can_block", can);
                        list.add(x);
                    }
                }
                o.addProperty("note", "answer with one block action mapping blockers to attackers ({} = no blocks)");
            }
        }
        return o;
    }

    // ------------------------------------------------------------------ state

    JsonObject state() {
        return query(this::stateOnGameThread);
    }

    private JsonObject stateOnGameThread(Decision d) {
        PhaseHandler ph = game.getPhaseHandler();
        JsonObject o = Json.ok();
        o.addProperty("turn", ph.getTurn());
        o.addProperty("phase", ph.getPhase() == null ? null : ph.getPhase().name());
        o.addProperty("active", ph.getPlayerTurn() == null ? null : ph.getPlayerTurn().getName());
        o.addProperty("priority", ph.getPriorityPlayer() == null ? null : ph.getPriorityPlayer().getName());
        o.add("decision", d == null ? null : d.toJson());
        o.addProperty("game_over", game.isGameOver());
        if (game.isGameOver() && game.getOutcome() != null) {
            o.addProperty("winner", game.getOutcome().isDraw() ? null : game.getOutcome().getWinningLobbyPlayer().getName());
        }
        if (crash != null) {
            o.addProperty("crash", crash.toString());
        }
        JsonArray players = new JsonArray();
        for (Player p : game.getRegisteredPlayers()) {
            JsonObject pj = new JsonObject();
            pj.addProperty("name", p.getName());
            pj.addProperty("life", p.getLife());
            pj.addProperty("poison", p.getPoisonCounters());
            pj.addProperty("lands_played", p.getLandsPlayedThisTurn());
            pj.add("hand", names(p.getCardsIn(ZoneType.Hand)));
            pj.add("library", names(p.getCardsIn(ZoneType.Library)));
            pj.add("graveyard", names(p.getCardsIn(ZoneType.Graveyard)));
            pj.add("exile", names(p.getCardsIn(ZoneType.Exile)));
            JsonArray bf = new JsonArray();
            for (Card c : p.getCardsIn(ZoneType.Battlefield)) bf.add(cardJson(c));
            pj.add("battlefield", bf);
            players.add(pj);
        }
        o.add("players", players);
        JsonArray stack = new JsonArray();
        for (SpellAbilityStackInstance si : game.getStack()) {
            JsonObject s = new JsonObject();
            Card src = si.getSourceCard();
            s.addProperty("card", src == null ? null : displayName(src));
            s.addProperty("card_id", src == null ? null : src.getId());
            s.addProperty("controller", si.getActivatingPlayer() == null ? null : si.getActivatingPlayer().getName());
            s.addProperty("text", si.getStackDescription());
            stack.add(s);
        }
        o.add("stack", stack);
        if (ph.inCombat() && ph.getCombat() != null) {
            Combat combat = ph.getCombat();
            JsonArray atts = new JsonArray();
            for (Card c : combat.getAttackers()) {
                JsonObject x = new JsonObject();
                x.addProperty("card", displayName(c));
                x.addProperty("card_id", c.getId());
                GameEntity def = combat.getDefenderByAttacker(c);
                x.addProperty("defender", def == null ? null : def.getName());
                x.add("blockers", names(combat.getBlockers(c)));
                atts.add(x);
            }
            o.add("combat", atts);
        }
        return o;
    }

    private static JsonObject cardJson(Card c) {
        JsonObject x = new JsonObject();
        x.addProperty("id", c.getId());
        x.addProperty("name", displayName(c));
        x.addProperty("tapped", c.isTapped());
        x.addProperty("sick", c.hasSickness());
        if (c.isCreature()) {
            x.addProperty("power", c.getNetPower());
            x.addProperty("toughness", c.getNetToughness());
            x.addProperty("damage", c.getDamage());
        }
        x.addProperty("creature", c.isCreature());
        x.addProperty("land", c.isLand());
        if (c.isToken()) x.addProperty("token", true);
        if (c.isFaceDown()) x.addProperty("face_down", true);
        Multiset<CounterType> counters = c.getCounters();
        if (counters != null && !counters.isEmpty()) {
            JsonObject cj = new JsonObject();
            for (Multiset.Entry<CounterType> e : counters.entrySet()) {
                CounterType ct = e.getElement();
                cj.addProperty(ct instanceof Enum<?> en ? en.name() : ct.getName(), e.getCount()); // same keys as setup

            }
            x.add("counters", cj);
        }
        GameEntity att = c.getEntityAttachedTo();
        if (att instanceof Card ac) {
            x.addProperty("attached_to", ac.getId());
            x.addProperty("attached_to_name", ac.getName());
        } else if (att instanceof Player ap) {
            x.addProperty("attached_to", ap.getName());
        }
        x.addProperty("controller", c.getController().getName());
        if (c.getOwner() != c.getController()) x.addProperty("owner", c.getOwner().getName());
        return x;
    }

    /** Card name as the script uses it: tokens lose Forge's " Token" suffix ("Food Token" -> "Food"). */
    static String displayName(Card c) {
        return c.isToken() ? Tokens.displayName(c.getName()) : c.getName();
    }

    static JsonArray names(Iterable<Card> cards) {
        JsonArray a = new JsonArray();
        for (Card c : cards) a.add(new JsonPrimitive(displayName(c)));
        return a;
    }
}
