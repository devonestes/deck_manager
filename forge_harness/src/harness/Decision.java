package harness;

import com.google.gson.JsonObject;

import forge.game.combat.Combat;
import forge.game.phase.PhaseType;
import forge.game.player.Player;

/** A point where the game thread is parked waiting for the script: who decides what, and when. */
record Decision(Kind kind, Player player, Combat combat, PhaseType phase, int turn, Player active, int stackSize) {
    enum Kind { PRIORITY, ATTACK, BLOCK }

    boolean isPriorityOf(Player p) {
        return kind == Kind.PRIORITY && player == p;
    }

    JsonObject toJson() {
        JsonObject o = new JsonObject();
        o.addProperty("kind", kind.name().toLowerCase());
        o.addProperty("player", player.getName());
        o.addProperty("phase", phase == null ? null : phase.name());
        o.addProperty("turn", turn);
        o.addProperty("active", active == null ? null : active.getName());
        o.addProperty("stack", stackSize);
        return o;
    }
}
