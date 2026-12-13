package harness;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import forge.StaticData;
import forge.game.phase.PhaseType;

/**
 * Turns a setup request into the text format of forge.game.GameState (the AI test / puzzle state format), which
 * Forge then applies to a fresh game: zones, life, tapped, summoning sickness, counters, damage, attachments.
 */
final class SetupState {
    private SetupState() {}

    static List<String> lines(JsonObject req, List<String> names, String active, PhaseType phase, int turn) {
        List<String> lines = new ArrayList<>();
        lines.add("turn=" + turn);
        lines.add("activeplayer=p" + names.indexOf(active));
        lines.add("activephase=" + phase.name());
        String filler = Json.str(req, "filler", "Wastes");
        int fill = Json.integer(req, "fill_library", 20);
        String placeholder = Json.str(req, "placeholder", "Evermind");
        String tokenSet = Json.str(req, "token_set", null);

        JsonArray players = req.getAsJsonArray("players");
        // battlefield cards get ids so auras/equipment can name what they are attached to
        int nextId = 1;
        Map<String, Integer> refs = new HashMap<>();
        List<List<JsonObject>> bfs = new ArrayList<>();
        List<List<Integer>> bfIds = new ArrayList<>();
        for (JsonElement pe : players) {
            List<JsonObject> bf = new ArrayList<>();
            List<Integer> ids = new ArrayList<>();
            JsonArray arr = pe.getAsJsonObject().getAsJsonArray("battlefield");
            if (arr != null) {
                for (JsonElement ce : arr) {
                    JsonObject co = ce.isJsonObject() ? ce.getAsJsonObject() : named(ce.getAsString());
                    int id = nextId++;
                    bf.add(co);
                    ids.add(id);
                    if (co.has("ref")) refs.put(co.get("ref").getAsString(), id);
                }
            }
            bfs.add(bf);
            bfIds.add(ids);
        }

        for (int i = 0; i < players.size(); i++) {
            JsonObject pj = players.get(i).getAsJsonObject();
            String key = "p" + i;
            // GameState treats a missing life as -1 and kills the player, so always give one
            lines.add(key + "life=" + Json.integer(pj, "life", 20));
            if (pj.has("poison")) lines.add(key + "counters=POISON=" + pj.get("poison").getAsInt());
            if (pj.has("lands_played")) lines.add(key + "landsplayed=" + pj.get("lands_played").getAsInt());

            List<String> hand = zone(pj, "hand");
            int hidden = Json.integer(pj, "hidden_hand", 0);
            for (int k = 0; k < hidden; k++) hand.add(placeholder);
            lines.add(key + "hand=" + join(hand));
            List<String> library = pj.has("library") ? zone(pj, "library") : new ArrayList<>();
            int fillThis = Json.integer(pj, "fill_library", fill);
            for (int k = 0; k < fillThis; k++) library.add(filler);
            lines.add(key + "library=" + join(library));
            lines.add(key + "graveyard=" + join(zone(pj, "graveyard")));
            lines.add(key + "exile=" + join(zone(pj, "exile")));

            List<String> bf = new ArrayList<>();
            List<JsonObject> cards = bfs.get(i);
            for (int k = 0; k < cards.size(); k++) {
                JsonObject co = cards.get(k);
                String name = Json.str(co, "name", null);
                StringBuilder sb = new StringBuilder(battlefieldName(co, tokenSet));
                if (Json.bool(co, "tapped", false)) sb.append("|Tapped");
                if (Json.bool(co, "sick", false)) sb.append("|SummonSick");
                if (co.has("set") && !sb.toString().startsWith("T:")) sb.append("|Set:").append(co.get("set").getAsString());
                if (co.has("counters")) {
                    List<String> cs = new ArrayList<>();
                    for (Map.Entry<String, JsonElement> e : co.getAsJsonObject("counters").entrySet()) {
                        cs.add(e.getKey().toUpperCase() + "=" + e.getValue().getAsInt());
                    }
                    if (!cs.isEmpty()) sb.append("|Counters:").append(String.join(",", cs));
                }
                if (co.has("damage") && co.get("damage").getAsInt() > 0) sb.append("|Damage:").append(co.get("damage").getAsInt());
                sb.append("|Id:").append(bfIds.get(i).get(k));
                if (co.has("attached_to")) {
                    String target = co.get("attached_to").getAsString();
                    Integer tid = refs.get(target);
                    if (tid == null) tid = findByName(bfs, bfIds, target, bfIds.get(i).get(k));
                    if (tid == null) throw new IllegalArgumentException(name + " is attached to '" + target + "', which is not on the battlefield");
                    sb.append("|AttachedTo:").append(tid);
                }
                bf.add(sb.toString());
            }
            lines.add(key + "battlefield=" + join(bf));
        }
        return lines;
    }

    /** A battlefield entry as GameState text: a card name, or "T:script" for a token. */
    private static String battlefieldName(JsonObject co, String tokenSet) {
        String name = Json.str(co, "name", null);
        if (name == null) throw new IllegalArgumentException("battlefield card without a name");
        JsonElement tok = co.get("token");
        String script = null;
        if (tok != null && tok.isJsonPrimitive() && tok.getAsJsonPrimitive().isString()) {
            script = tok.getAsString();
        } else if ((tok != null && tok.getAsBoolean()) || StaticData.instance().getCommonCards().getCard(name) == null) {
            script = Tokens.script(name, tokenSet);
            if (script == null) throw new IllegalArgumentException("Forge has no card or token named '" + name + "'");
        }
        if (script == null) return check(name);
        String set = Json.str(co, "set", tokenSet);
        return "T:" + script + (set != null && Tokens.inSet(script, set) ? "|Set:" + set : "");
    }

    private static Integer findByName(List<List<JsonObject>> bfs, List<List<Integer>> ids, String name, int self) {
        for (int i = 0; i < bfs.size(); i++) {
            for (int k = 0; k < bfs.get(i).size(); k++) {
                if (ids.get(i).get(k) != self && name.equalsIgnoreCase(Json.str(bfs.get(i).get(k), "name", ""))) {
                    return ids.get(i).get(k);
                }
            }
        }
        return null;
    }

    private static JsonObject named(String name) {
        JsonObject o = new JsonObject();
        o.addProperty("name", name);
        return o;
    }

    private static List<String> zone(JsonObject pj, String key) {
        List<String> out = new ArrayList<>();
        JsonArray arr = pj.getAsJsonArray(key);
        if (arr == null) return out;
        for (JsonElement e : arr) {
            out.add(check(e.isJsonObject() ? Json.str(e.getAsJsonObject(), "name", null) : e.getAsString()));
        }
        return out;
    }

    /** Fails early on names Forge doesn't know (GameState would only log and drop them). */
    private static String check(String name) {
        if (name == null) throw new IllegalArgumentException("card without a name");
        if (name.contains(";") || name.contains("|")) throw new IllegalArgumentException("card name can't contain ';' or '|': " + name);
        if (name.startsWith("t:") || name.startsWith("T:")) return name; // token scripts pass through
        if (StaticData.instance().getCommonCards().getCard(name) == null) {
            throw new IllegalArgumentException("Forge has no card named '" + name + "'");
        }
        return name;
    }

    private static String join(List<String> cards) {
        return String.join(";", cards);
    }
}
