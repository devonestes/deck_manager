package harness;

import java.util.ArrayList;
import java.util.List;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import forge.ai.AiPlayDecision;
import forge.ai.PlayerControllerAi;
import forge.game.GameEntity;
import forge.game.card.Card;
import forge.game.player.Player;
import forge.game.spellability.SpellAbility;

/**
 * Targets for a scripted spell or ability. The script gives one entry per targeting part of the ability chain, in
 * order; an entry is a player name, a card name, "#&lt;card id&gt;", {"name":..,"controller":..}, {"id":..}, or a list of
 * those for a part with several targets. Parts the script leaves out are chosen by Forge's AI.
 */
final class Targets {
    private Targets() {}

    static boolean uses(SpellAbility sa) {
        for (SpellAbility s = sa; s != null; s = s.getSubAbility()) {
            if (s.usesTargeting()) return true;
        }
        return false;
    }

    private static List<SpellAbility> chain(SpellAbility sa) {
        List<SpellAbility> out = new ArrayList<>();
        for (SpellAbility s = sa; s != null; s = s.getSubAbility()) {
            if (s.usesTargeting()) out.add(s);
        }
        return out;
    }

    private static boolean valid(List<SpellAbility> parts) {
        for (SpellAbility s : parts) {
            if (!s.isTargetNumberValid()) return false;
        }
        return true;
    }

    /** Sets the targets; returns null when they are legal, else why not. Runs on the game thread. */
    static String set(SpellAbility sa, Player p, JsonArray specs) {
        List<SpellAbility> parts = chain(sa);
        if (parts.isEmpty()) {
            return specs != null && !specs.isEmpty() ? "it has no targets, but targets were given" : null;
        }
        for (SpellAbility s : parts) s.resetTargets();
        int given = specs == null ? 0 : specs.size();
        if (given > parts.size()) {
            return "it has " + parts.size() + " targeting part(s), " + given + " target entries were given";
        }
        for (int k = 0; k < given; k++) {
            SpellAbility s = parts.get(k);
            JsonElement spec = specs.get(k);
            List<JsonElement> wanted = new ArrayList<>();
            if (spec.isJsonArray()) spec.getAsJsonArray().forEach(wanted::add); else wanted.add(spec);
            List<GameEntity> cands = s.getTargetRestrictions().getAllCandidates(s, false);
            for (JsonElement w : wanted) {
                GameEntity ent = resolve(w, cands);
                if (ent == null) {
                    return "no legal target " + w + " for '" + s + "' (legal: " + describe(cands) + ")";
                }
                s.getTargets().add(ent);
            }
        }
        if (given < parts.size()) {
            // Let the AI fill in the rest: first as if it wanted to play it, then as a mandatory choice.
            PlayerControllerAi pc = (PlayerControllerAi) p.getController();
            if (given == 0) {
                AiPlayDecision d = pc.getAi().canPlaySa(sa);
                if (d != AiPlayDecision.WillPlay || !valid(parts)) {
                    for (SpellAbility s : parts) s.resetTargets();
                    pc.getAi().doTrigger(sa, true);
                }
            } else {
                for (int k = given; k < parts.size(); k++) {
                    if (!parts.get(k).isTargetNumberValid()) pc.getAi().doTrigger(parts.get(k), true);
                }
            }
        }
        if (!valid(parts)) {
            StringBuilder sb = new StringBuilder("targets are not legal");
            for (SpellAbility s : parts) {
                sb.append("; '").append(s).append("' has ").append(s.getTargets().size()).append(" target(s), legal: ")
                  .append(describe(s.getTargetRestrictions().getAllCandidates(s, false)));
            }
            return sb.toString();
        }
        return null;
    }

    private static GameEntity resolve(JsonElement w, List<GameEntity> cands) {
        String name = null;
        String controller = null;
        Integer id = null;
        if (w.isJsonObject()) {
            JsonObject o = w.getAsJsonObject();
            name = Json.str(o, "name", null);
            controller = Json.str(o, "controller", null);
            if (o.has("id")) id = o.get("id").getAsInt();
        } else {
            String s = w.getAsString();
            if (s.startsWith("#")) {
                try {
                    id = Integer.parseInt(s.substring(1));
                } catch (NumberFormatException e) {
                    return null;
                }
            } else {
                name = s;
            }
        }
        for (GameEntity ge : cands) {
            if (id != null) {
                if (ge instanceof Card c && c.getId() == id) return ge;
                continue;
            }
            if (ge instanceof Player pl) {
                if (pl.getName().equalsIgnoreCase(name) && controller == null) return ge;
            } else if (ge instanceof Card c && Session.nameMatches(c, name)) {
                if (controller == null || c.getController().getName().equalsIgnoreCase(controller)) return ge;
            }
        }
        return null;
    }

    private static String describe(List<GameEntity> cands) {
        List<String> out = new ArrayList<>();
        for (GameEntity ge : cands) {
            out.add(ge instanceof Card c ? c.getName() + " #" + c.getId() + " (" + c.getController().getName() + ")" : ge.getName());
        }
        return out.toString();
    }
}
