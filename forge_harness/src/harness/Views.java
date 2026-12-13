package harness;

import com.google.common.collect.Multiset;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;

import forge.card.CardType;
import forge.card.MagicColor;
import forge.game.Game;
import forge.game.GameEntity;
import forge.game.card.Card;
import forge.game.card.CounterType;
import forge.game.combat.Combat;
import forge.game.mana.ManaPool;
import forge.game.phase.PhaseHandler;
import forge.game.player.Player;
import forge.game.spellability.SpellAbilityStackInstance;
import forge.game.zone.ZoneType;

/** JSON views of a game: the observation one player may see, and the full state for logging. */
final class Views {
    private Views() {}

    static final String FACE_DOWN = "Face-down";

    static String name(Card c) {
        return Session.displayName(c);
    }

    /** A card as its controller (or anyone, if it is face up) sees it. hidden = seen by someone who may not look. */
    static JsonObject card(Card c, boolean hidden) {
        JsonObject x = new JsonObject();
        x.addProperty("id", c.getId());
        boolean secret = hidden && c.isFaceDown();
        x.addProperty("name", secret ? FACE_DOWN : name(c));
        if (c.isInZone(ZoneType.Battlefield)) {
            x.addProperty("tapped", c.isTapped());
            x.addProperty("sick", c.isSick());
        }
        if (c.isCreature()) {
            x.addProperty("power", c.getNetPower());
            x.addProperty("toughness", c.getNetToughness());
            if (c.getDamage() > 0) x.addProperty("damage", c.getDamage());
        }
        if (!secret) {
            JsonArray types = new JsonArray();
            for (CardType.CoreType t : c.getType().getCoreTypes()) types.add(t.name());
            for (String t : c.getType().getSubtypes()) types.add(t);
            x.add("types", types);
            if (!c.isLand() && c.getManaCost() != null) x.addProperty("cmc", c.getCMC());
        }
        Multiset<CounterType> counters = c.getCounters();
        if (counters != null && !counters.isEmpty()) {
            JsonObject cj = new JsonObject();
            for (Multiset.Entry<CounterType> e : counters.entrySet()) {
                CounterType ct = e.getElement();
                cj.addProperty(ct instanceof Enum<?> en ? en.name() : ct.getName(), e.getCount());
            }
            x.add("counters", cj);
        }
        GameEntity att = c.getEntityAttachedTo();
        if (att instanceof Card ac) {
            x.addProperty("attached_to", ac.getId());
        } else if (att instanceof Player ap) {
            x.addProperty("attached_to", ap.getName());
        }
        if (c.isToken()) x.addProperty("token", true);
        if (c.isFaceDown()) x.addProperty("face_down", true);
        x.addProperty("controller", c.getController().getName());
        return x;
    }

    static JsonArray cards(Iterable<Card> cards, boolean hidden) {
        JsonArray a = new JsonArray();
        for (Card c : cards) a.add(card(c, hidden));
        return a;
    }

    private static JsonArray faceUpOnly(Iterable<Card> cards) {
        JsonArray a = new JsonArray();
        for (Card c : cards) {
            if (!c.isFaceDown()) a.add(card(c, true));
        }
        return a;
    }

    static JsonElement entity(GameEntity ge) {
        if (ge instanceof Card c) return new JsonPrimitive(c.getId());
        return new JsonPrimitive(ge.getName());
    }

    static JsonObject header(Game game) {
        PhaseHandler ph = game.getPhaseHandler();
        JsonObject o = new JsonObject();
        o.addProperty("turn", ph.getTurn());
        o.addProperty("phase", ph.getPhase() == null ? null : ph.getPhase().name());
        o.addProperty("active", ph.getPlayerTurn() == null ? null : ph.getPlayerTurn().getName());
        o.addProperty("priority", ph.getPriorityPlayer() == null ? null : ph.getPriorityPlayer().getName());
        return o;
    }

    static JsonArray stack(Game game, Player viewer) {
        JsonArray stack = new JsonArray();
        for (SpellAbilityStackInstance si : game.getStack()) {
            JsonObject s = new JsonObject();
            Card src = si.getSourceCard();
            boolean secret = src != null && src.isFaceDown() && viewer != null && src.getController() != viewer;
            s.addProperty("card", src == null ? null : secret ? FACE_DOWN : name(src));
            s.addProperty("card_id", src == null ? null : src.getId());
            s.addProperty("controller", si.getActivatingPlayer() == null ? null : si.getActivatingPlayer().getName());
            s.addProperty("text", secret ? "" : si.getStackDescription());
            stack.add(s);
        }
        return stack;
    }

    static JsonArray combat(Game game) {
        Combat combat = game.getPhaseHandler().inCombat() ? game.getPhaseHandler().getCombat() : null;
        if (combat == null) return null;
        JsonArray atts = new JsonArray();
        for (Card c : combat.getAttackers()) {
            JsonObject x = new JsonObject();
            x.addProperty("attacker", c.getId());
            x.addProperty("name", name(c));
            GameEntity def = combat.getDefenderByAttacker(c);
            x.add("defender", def == null ? null : entity(def));
            JsonArray bl = new JsonArray();
            for (Card b : combat.getBlockers(c)) bl.add(b.getId());
            x.add("blockers", bl);
            atts.add(x);
        }
        return atts;
    }

    private static JsonObject manaPool(Player p) {
        ManaPool pool = p.getManaPool();
        if (pool.isEmpty()) return null;
        JsonObject m = new JsonObject();
        for (byte color : new byte[] {MagicColor.WHITE, MagicColor.BLUE, MagicColor.BLACK, MagicColor.RED, MagicColor.GREEN, MagicColor.COLORLESS}) {
            int n = pool.getAmountOfColor(color);
            if (n > 0) m.addProperty(MagicColor.toShortString(color), n);
        }
        return m;
    }

    /** What viewer is allowed to see: never the opponent's hand or either library's contents. */
    static JsonObject observation(Game game, Player viewer) {
        JsonObject o = header(game);
        o.add("stack", stack(game, viewer));
        JsonArray combat = combat(game);
        if (combat != null) o.add("combat", combat);
        JsonObject me = new JsonObject();
        me.addProperty("name", viewer.getName());
        me.addProperty("life", viewer.getLife());
        me.addProperty("poison", viewer.getPoisonCounters());
        me.addProperty("lands_played", viewer.getLandsPlayedThisTurn());
        me.add("hand", cards(viewer.getCardsIn(ZoneType.Hand), false));
        me.addProperty("library_count", viewer.getCardsIn(ZoneType.Library).size());
        me.add("graveyard", cards(viewer.getCardsIn(ZoneType.Graveyard), false));
        me.add("exile", cards(viewer.getCardsIn(ZoneType.Exile), false));
        me.add("battlefield", cards(viewer.getCardsIn(ZoneType.Battlefield), false));
        JsonObject pool = manaPool(viewer);
        if (pool != null) me.add("mana_pool", pool);
        o.add("me", me);
        for (Player opp : game.getRegisteredPlayers()) {
            if (opp == viewer) continue;
            JsonObject oj = new JsonObject();
            oj.addProperty("name", opp.getName());
            oj.addProperty("life", opp.getLife());
            oj.addProperty("poison", opp.getPoisonCounters());
            oj.addProperty("lands_played", opp.getLandsPlayedThisTurn());
            oj.addProperty("hand_count", opp.getCardsIn(ZoneType.Hand).size());
            oj.addProperty("library_count", opp.getCardsIn(ZoneType.Library).size());
            oj.add("graveyard", cards(opp.getCardsIn(ZoneType.Graveyard), true));
            oj.add("exile", faceUpOnly(opp.getCardsIn(ZoneType.Exile)));
            oj.add("battlefield", cards(opp.getCardsIn(ZoneType.Battlefield), true));
            o.add("opponent", oj);
        }
        return o;
    }

    /** Everything, for debugging and logs. */
    static JsonObject full(Game game) {
        JsonObject o = header(game);
        o.add("stack", stack(game, null));
        JsonArray combat = combat(game);
        if (combat != null) o.add("combat", combat);
        JsonArray players = new JsonArray();
        for (Player p : game.getRegisteredPlayers()) {
            JsonObject pj = new JsonObject();
            pj.addProperty("name", p.getName());
            pj.addProperty("life", p.getLife());
            pj.addProperty("poison", p.getPoisonCounters());
            pj.addProperty("lands_played", p.getLandsPlayedThisTurn());
            pj.add("hand", cards(p.getCardsIn(ZoneType.Hand), false));
            pj.add("library", Session.names(p.getCardsIn(ZoneType.Library)));
            pj.add("graveyard", cards(p.getCardsIn(ZoneType.Graveyard), false));
            pj.add("exile", cards(p.getCardsIn(ZoneType.Exile), false));
            pj.add("battlefield", cards(p.getCardsIn(ZoneType.Battlefield), false));
            players.add(pj);
        }
        o.add("players", players);
        return o;
    }
}
