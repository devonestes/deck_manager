package harness;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.LinkedHashMap;
import java.util.function.Function;
import java.util.function.Supplier;

import org.apache.commons.lang3.tuple.ImmutablePair;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;

import forge.LobbyPlayer;
import forge.ai.ComputerUtil;
import forge.ai.ComputerUtilAbility;
import forge.ai.ComputerUtilCost;
import forge.ai.ComputerUtilMana;
import forge.ai.PlayerControllerAi;
import forge.card.ColorSet;
import forge.game.Game;
import forge.game.GameActionUtil;
import forge.game.GameEntity;
import forge.game.ability.ApiType;
import forge.game.card.Card;
import forge.game.card.CardCollection;
import forge.game.card.CardCollectionView;
import forge.game.combat.Combat;
import forge.game.combat.CombatUtil;
import forge.game.cost.Cost;
import forge.game.cost.CostPart;
import forge.game.player.DelayedReveal;
import forge.game.player.Player;
import forge.game.player.PlayerActionConfirmMode;
import forge.game.replacement.ReplacementEffect;
import forge.game.spellability.AbilitySub;
import forge.game.spellability.OptionalCostValue;
import forge.game.spellability.SpellAbility;
import forge.game.spellability.TargetRestrictions;
import forge.game.trigger.WrappedAbility;
import forge.game.zone.ZoneType;
import forge.util.collect.FCollectionView;

/**
 * Forge's AI controller with every decision routed through the {@link Bridge}: handed to the runner when it asked
 * for that kind, otherwise made by the AI and reported. Outside the live game (AI simulations, worker threads, or
 * while the AI itself is deciding) it is a plain AI controller.
 */
final class BridgeController extends PlayerControllerAi {
    private final Bridge bridge;
    /** The ability the runner picked at the last priority; anything else being played was picked by Forge. */
    private SpellAbility runnerChosen;
    private String lastFailed;

    BridgeController(Game game, Player p, LobbyPlayer lp, Bridge bridge) {
        super(game, p, lp);
        this.bridge = bridge;
    }

    private boolean live() {
        return bridge.live(getGame());
    }

    private static <T> Bridge.Spec<T> spec(JsonArray options, int min, int max, JsonObject context, Bridge.Parser<T> parser) {
        return new Bridge.Spec<>(options, min, max, context, parser);
    }

    /** Decisions only reported, never handed off. */
    private <T> T report(String kind, Supplier<T> ai, Function<T, JsonElement> summary) {
        T r = bridge.ai(ai);
        bridge.record(player, kind, summary.apply(r), false);
        return r;
    }

    // ------------------------------------------------------------------ helpers

    static JsonObject source(SpellAbility sa) {
        JsonObject o = new JsonObject();
        if (sa != null && sa.getHostCard() != null) {
            o.addProperty("source", Views.name(sa.getHostCard()));
            o.addProperty("source_id", sa.getHostCard().getId());
            o.addProperty("text", sa.toString());
        }
        return o;
    }

    static JsonElement id(GameEntity ge) {
        return Views.entity(ge);
    }

    static JsonArray ids(Iterable<? extends GameEntity> l) {
        JsonArray a = new JsonArray();
        if (l != null) for (GameEntity ge : l) a.add(id(ge));
        return a;
    }

    /** Readable id list for auto reports: "Name#id" for cards, the name for players. */
    static JsonArray named(Iterable<? extends GameEntity> l) {
        JsonArray a = new JsonArray();
        if (l != null) {
            for (GameEntity ge : l) a.add(ge instanceof Card c ? Views.name(c) + "#" + c.getId() : ge.getName());
        }
        return a;
    }

    static JsonArray entityOptions(Iterable<? extends GameEntity> l) {
        JsonArray a = new JsonArray();
        for (GameEntity ge : l) {
            if (ge instanceof Card c) {
                JsonObject o = Views.card(c, false);
                o.addProperty("zone", c.getZone() == null ? null : c.getZone().getZoneType().name());
                a.add(o);
            } else {
                JsonObject o = new JsonObject();
                o.addProperty("id", ge.getName());
                o.addProperty("player", true);
                a.add(o);
            }
        }
        return a;
    }

    static <T extends GameEntity> T find(Iterable<T> pool, JsonElement idEl) {
        if (idEl == null || idEl.isJsonNull()) throw new IllegalArgumentException("null id");
        String s = idEl.getAsString();
        Integer num = null;
        try {
            num = Integer.parseInt(s.startsWith("#") ? s.substring(1) : s);
        } catch (NumberFormatException ignored) {
            // a player name
        }
        for (T ge : pool) {
            if (ge instanceof Card c) {
                if (num != null && c.getId() == num) return ge;
            } else if (ge.getName().equals(s)) {
                return ge;
            }
        }
        throw new IllegalArgumentException(s + " is not one of the options");
    }

    static <T extends GameEntity> List<T> pickList(Iterable<T> pool, JsonElement choice, int min, int max) {
        if (choice == null || !choice.isJsonArray()) throw new IllegalArgumentException("expected a list of ids");
        List<T> out = new ArrayList<>();
        for (JsonElement e : choice.getAsJsonArray()) {
            T t = find(pool, e);
            if (out.contains(t)) throw new IllegalArgumentException(e + " chosen twice");
            out.add(t);
        }
        if (out.size() < min || out.size() > max) {
            throw new IllegalArgumentException("choose between " + min + " and " + max + ", got " + out.size());
        }
        return out;
    }

    // ------------------------------------------------------------------ game start

    @Override
    public Player chooseStartingPlayer(boolean isFirstGame) {
        if (bridge.first != null && !bridge.first.equals("random")) {
            for (Player p : getGame().getRegisteredPlayers()) {
                if (p.getName().equals(bridge.first)) return p;
            }
        }
        return super.chooseStartingPlayer(isFirstGame);
    }

    @Override
    public boolean mulliganKeepHand(Player firstPlayer, int cardsToReturn) {
        if (!live()) return super.mulliganKeepHand(firstPlayer, cardsToReturn);
        return bridge.decide(player, "mulligan", () -> super.mulliganKeepHand(firstPlayer, cardsToReturn), JsonPrimitive::new, () -> {
            JsonArray opts = new JsonArray();
            for (boolean b : new boolean[] {true, false}) {
                JsonObject o = new JsonObject();
                o.addProperty("id", b);
                o.addProperty("keep", b);
                opts.add(o);
            }
            JsonObject ctx = new JsonObject();
            ctx.addProperty("mulligans", cardsToReturn);
            ctx.addProperty("on_play", firstPlayer == player);
            return spec(opts, 1, 1, ctx, c -> c.getAsBoolean());
        });
    }

    @Override
    public CardCollectionView tuckCardsViaMulligan(CardCollectionView hand, int cardsToReturn) {
        if (!live() || cardsToReturn <= 0) return super.tuckCardsViaMulligan(hand, cardsToReturn);
        CardCollection pool = new CardCollection(hand);
        return bridge.decide(player, "bottom", () -> super.tuckCardsViaMulligan(new CardCollection(pool), cardsToReturn), BridgeController::named, () -> {
            JsonObject ctx = new JsonObject();
            ctx.addProperty("count", cardsToReturn);
            return spec(entityOptions(pool), cardsToReturn, cardsToReturn, ctx,
                    c -> new CardCollection(pickList(pool, c, cardsToReturn, cardsToReturn)));
        });
    }

    // ------------------------------------------------------------------ priority

    private JsonElement playSummary(List<SpellAbility> l) {
        if (l == null || l.isEmpty()) return new JsonPrimitive("pass");
        JsonArray a = new JsonArray();
        for (SpellAbility sa : l) {
            JsonObject o = new JsonObject();
            o.addProperty("do", sa.isLandAbility() ? "play_land" : sa.isSpell() ? "cast" : "activate");
            o.addProperty("card", Views.name(sa.getHostCard()));
            o.addProperty("card_id", sa.getHostCard().getId());
            if (!sa.isSpell() && !sa.isLandAbility()) o.addProperty("text", sa.toString());
            JsonArray t = new JsonArray();
            for (SpellAbility s = sa; s != null; s = s.getSubAbility()) {
                if (s.usesTargeting()) t.addAll(named(s.getTargets().getTargetEntities()));
            }
            if (!t.isEmpty()) o.add("targets", t);
            a.add(o);
        }
        return a.size() == 1 ? a.get(0) : a;
    }

    /** Every playable land, spell and non-mana ability, with optional and additional cost variants spelled out. */
    private List<SpellAbility> playable() {
        List<SpellAbility> out = new ArrayList<>();
        for (Card c : ComputerUtilAbility.getAvailableCards(getGame(), player)) {
            for (SpellAbility sa : Session.listableAbilities(c, player)) {
                if (sa.isLandAbility()) {
                    out.add(sa);
                    continue;
                }
                sa.setActivatingPlayer(player);
                for (SpellAbility v : GameActionUtil.getAdditionalCostSpell(sa)) {
                    List<SpellAbility> variants = new ArrayList<>();
                    variants.add(v);
                    List<OptionalCostValue> opt = GameActionUtil.getOptionalCostValues(v);
                    for (OptionalCostValue o : opt) variants.add(GameActionUtil.addOptionalCosts(v, List.of(o)));
                    if (opt.size() > 1) variants.add(GameActionUtil.addOptionalCosts(v, opt));
                    for (SpellAbility x : variants) {
                        x.setActivatingPlayer(player);
                        if (ComputerUtilCost.canPayCost(x, player, false)) out.add(x);
                    }
                }
            }
        }
        return out;
    }

    private static JsonObject playOption(int id, SpellAbility sa) {
        JsonObject x = new JsonObject();
        x.addProperty("id", id);
        x.addProperty("do", sa.isLandAbility() ? "play_land" : sa.isSpell() ? "cast" : "activate");
        Card c = sa.getHostCard();
        x.addProperty("type", sa.isLandAbility() ? "land" : sa.isSpell() ? "spell" : "ability");
        if (sa.isSpell()) {
            x.addProperty("instant_speed", c.isInstant() || sa.withFlash(c, sa.getActivatingPlayer()));
        } else if (!sa.isLandAbility()) {
            x.addProperty("instant_speed", sa.getRestrictions() == null || !sa.getRestrictions().isSorcerySpeed());
        }
        x.addProperty("card", Views.name(c));
        x.addProperty("card_id", c.getId());
        x.addProperty("zone", c.getZone() == null ? null : c.getZone().getZoneType().name());
        x.addProperty("text", sa.toString());
        if (!sa.isLandAbility() && sa.getPayCosts() != null) x.addProperty("cost", sa.getPayCosts().toSimpleString());
        JsonArray oa = new JsonArray();
        for (forge.game.spellability.OptionalCost o : sa.getOptionalCosts()) oa.add(o.name());
        if (!oa.isEmpty()) x.add("optional_costs", oa);
        if (Targets.uses(sa)) x.addProperty("targets", true);
        if (sa.costHasManaX()) x.addProperty("x", true);
        return x;
    }

    @Override
    public List<SpellAbility> chooseSpellAbilityToPlay() {
        if (!live()) return super.chooseSpellAbilityToPlay();
        runnerChosen = null;
        return bridge.decide(player, "priority", () -> super.chooseSpellAbilityToPlay(), this::playSummary, () -> {
            List<SpellAbility> list = playable();
            JsonArray opts = new JsonArray();
            JsonObject pass = new JsonObject();
            pass.addProperty("id", 0);
            pass.addProperty("do", "pass");
            opts.add(pass);
            for (int i = 0; i < list.size(); i++) opts.add(playOption(i + 1, list.get(i)));
            JsonObject ctx = new JsonObject();
            ctx.addProperty("stack", getGame().getStack().size());
            if (lastFailed != null) ctx.addProperty("last_failed", lastFailed);
            lastFailed = null;
            return spec(opts, 1, 1, ctx, c -> {
                int i = c.getAsInt();
                if (i == 0) return null;
                if (i < 1 || i > list.size()) throw new IllegalArgumentException("no option " + i);
                runnerChosen = list.get(i - 1);
                List<SpellAbility> r = new ArrayList<>();
                r.add(runnerChosen);
                return r;
            });
        });
    }

    @Override
    public boolean playChosenSpellAbility(SpellAbility sa) {
        if (!live()) return super.playChosenSpellAbility(sa);
        if (sa != runnerChosen) {
            return bridge.aiAllowing(PAY, () -> super.playChosenSpellAbility(sa));
        }
        runnerChosen = null;
        String what = Views.name(sa.getHostCard());
        if (sa.isLandAbility()) {
            if (sa.canPlay()) {
                sa.resolve();
            } else {
                lastFailed = what + ": the land can't be played now";
            }
            return true;
        }
        if (sa.costHasManaX() && sa.getXManaCostPaid() == null) {
            int max;
            try {
                max = Math.max(0, ComputerUtilMana.determineLeftoverMana(sa, player, false));
            } catch (RuntimeException e) {
                max = 20;
            }
            final int maxX = max;
            Integer x = bridge.decide(player, "x_value", () -> maxX, JsonPrimitive::new, () -> {
                JsonObject ctx = source(sa);
                return spec(new JsonArray(), 0, maxX, ctx, c -> {
                    int v = c.getAsInt();
                    if (v < 0 || v > maxX) throw new IllegalArgumentException("X must be within 0.." + maxX);
                    return v;
                });
            });
            sa.setXManaCostPaid(x);
        }
        boolean runnerTargets = bridge.handedOff(player, "targets");
        if (!runnerTargets && sa.getApi() != ApiType.Charm && Targets.uses(sa)) {
            // the AI's own target choice, made while the card is still where it was cast from
            String err = bridge.ai(() -> Targets.set(sa, player, null));
            bridge.record(player, "targets", err == null ? targetSummary(sa) : new JsonPrimitive("none: " + err), false);
        }
        boolean played;
        try {
            played = playWithRollback(sa, root -> chooseTargets(root, runnerTargets));
        } catch (Bridge.Abort a) {
            throw a;
        }
        if (!played) lastFailed = what + ": not cast (illegal targets, unpayable cost or no legal choice)";
        return true;
    }

    private static JsonElement targetSummary(SpellAbility sa) {
        JsonArray t = new JsonArray();
        for (SpellAbility s = sa; s != null; s = s.getSubAbility()) {
            if (s.usesTargeting()) t.addAll(named(s.getTargets().getTargetEntities()));
        }
        return t;
    }

    private static List<SpellAbility> targetingParts(SpellAbility root) {
        List<SpellAbility> parts = new ArrayList<>();
        for (SpellAbility s = root; s != null; s = s.getSubAbility()) {
            if (s.usesTargeting()) parts.add(s);
        }
        return parts;
    }

    /** Targets for a spell or ability being put on the stack (after its modes were chosen). */
    private void chooseTargets(SpellAbility root, boolean runner) {
        List<SpellAbility> parts = targetingParts(root);
        if (parts.isEmpty()) return;
        if (!runner) {
            boolean valid = parts.stream().allMatch(SpellAbility::isTargetNumberValid);
            if (!valid) {
                bridge.ai(() -> getAi().doTrigger(root, true));
                for (SpellAbility s : parts) {
                    if (!s.isTargetNumberValid()) bridge.ai(() -> getAi().doTrigger(s, true));
                }
                bridge.record(player, "targets", targetSummary(root), false);
            }
            return;
        }
        for (SpellAbility s : parts) targetDecision(root, s);
    }

    /** One targeting part handed to the runner; false if it has no legal targets. */
    private boolean targetDecision(SpellAbility root, SpellAbility s) {
        TargetRestrictions tr = s.getTargetRestrictions();
        Card host = s.getHostCard();
        s.resetTargets();
        List<GameEntity> cands = tr.getAllCandidates(s, false);
        int min = tr.getMinTargets(host, s);
        int max = Math.min(tr.getMaxTargets(host, s), cands.size());
        if (cands.isEmpty() || max == 0) return min == 0;
        List<GameEntity> chosen = bridge.decide(player, "targets", () -> {
            s.resetTargets();
            getAi().doTrigger(s, true);
            List<GameEntity> l = new ArrayList<>();
            for (GameEntity ge : s.getTargets().getTargetEntities()) l.add(ge);
            return l;
        }, BridgeController::named, () -> {
            JsonObject ctx = source(root);
            ctx.addProperty("targeting", s.toString());
            int mn = Math.min(min, max);
            return spec(entityOptions(cands), mn, max, ctx, c -> pickList(cands, c, mn, max));
        });
        s.resetTargets();
        for (GameEntity ge : chosen) s.getTargets().add(ge);
        return true;
    }

    private static final Set<String> MODE = Set.of("mode");
    private static final Set<String> PAY = Set.of("pay_mana");

    /** The order simultaneous triggers go on the stack: the first is put on the stack first and resolves last. */
    private List<SpellAbility> orderTriggers(List<SpellAbility> sas) {
        if (sas.size() < 2) return new ArrayList<>(sas);
        List<SpellAbility> pool = new ArrayList<>(sas);
        return bridge.decide(player, "trigger_order", () -> orderSimultaneousSa(new ArrayList<>(pool)), l -> {
            JsonArray a = new JsonArray();
            for (SpellAbility sa : l) a.add(Views.name(sa.getHostCard()) + "#" + sa.getHostCard().getId() + ": " + sa.getStackDescription());
            return a;
        }, () -> {
            JsonArray opts = new JsonArray();
            for (int i = 0; i < pool.size(); i++) {
                SpellAbility sa = pool.get(i);
                JsonObject o = new JsonObject();
                o.addProperty("id", i);
                o.addProperty("source", Views.name(sa.getHostCard()));
                o.addProperty("source_id", sa.getHostCard().getId());
                o.addProperty("text", sa.getStackDescription());
                opts.add(o);
            }
            JsonObject ctx = new JsonObject();
            ctx.addProperty("order", "first in the list is put on the stack first, so it resolves last");
            return spec(opts, pool.size(), pool.size(), ctx, c -> {
                List<SpellAbility> out = new ArrayList<>();
                for (JsonElement e : c.getAsJsonArray()) {
                    int i = e.getAsInt();
                    if (i < 0 || i >= pool.size()) throw new IllegalArgumentException("no trigger " + i);
                    if (out.contains(pool.get(i))) throw new IllegalArgumentException("trigger " + i + " listed twice");
                    out.add(pool.get(i));
                }
                if (out.size() != pool.size()) throw new IllegalArgumentException("list all " + pool.size() + " triggers");
                return out;
            });
        });
    }

    @Override
    public void orderAndPlaySimultaneousSa(List<SpellAbility> activePlayerSAs) {
        if (!live()) {
            super.orderAndPlaySimultaneousSa(activePlayerSAs);
            return;
        }
        if (!bridge.handedOff(player, "targets")) {
            // one at a time, in the chosen order (what super does), so a modal trigger's mode stays a live decision
            List<SpellAbility> ordered = orderTriggers(activePlayerSAs);
            for (SpellAbility sa : ordered) {
                SpellAbility root = sa instanceof WrappedAbility w ? w.getWrappedAbility() : sa;
                Supplier<Object> put = () -> {
                    super.orderAndPlaySimultaneousSa(List.of(sa));
                    return null;
                };
                if (root.getApi() == ApiType.Charm) {
                    bridge.aiAllowing(MODE, put);
                } else {
                    bridge.ai(put);
                }
                if (Targets.uses(root)) {
                    JsonObject o = new JsonObject();
                    o.addProperty("source", Views.name(sa.getHostCard()) + "#" + sa.getHostCard().getId());
                    o.add("targets", targetSummary(root));
                    bridge.record(player, "targets", o, false);
                }
            }
            return;
        }
        List<SpellAbility> ordered = orderTriggers(activePlayerSAs);
        for (SpellAbility sa : ordered) {
            SpellAbility root = sa instanceof WrappedAbility w ? w.getWrappedAbility() : sa;
            boolean mine = sa.isTrigger() && !sa.isCopied() && root.getApi() != ApiType.Charm
                    && !root.hasParam("TargetingPlayer") && Targets.uses(root);
            if (mine) {
                boolean ok = true;
                for (SpellAbility s : targetingParts(root)) {
                    if (!targetDecision(root, s)) {
                        ok = false;
                        break;
                    }
                }
                if (ok && targetingParts(root).stream().allMatch(SpellAbility::isTargetNumberValid)) {
                    ComputerUtil.playStack(sa, player, getGame());
                    continue;
                }
                for (SpellAbility s : targetingParts(root)) s.resetTargets();
            }
            Supplier<Object> put = () -> {
                super.orderAndPlaySimultaneousSa(List.of(sa));
                return null;
            };
            if (root.getApi() == ApiType.Charm) {
                bridge.aiAllowing(MODE, put); // the mode is the runner's; the targets of a modal trigger stay with the AI
            } else {
                bridge.ai(put);
            }
        }
    }

    // ------------------------------------------------------------------ combat

    @Override
    public void declareAttackers(Player attacker, Combat combat) {
        if (!live()) {
            super.declareAttackers(attacker, combat);
            return;
        }
        bridge.decide(player, "attack", () -> {
            super.declareAttackers(attacker, combat);
            return combat;
        }, cb -> {
            JsonArray a = new JsonArray();
            for (Card c : cb.getAttackers()) {
                JsonObject o = new JsonObject();
                o.addProperty("attacker", Views.name(c) + "#" + c.getId());
                o.add("defender", id(cb.getDefenderByAttacker(c)));
                a.add(o);
            }
            return a;
        }, () -> {
            List<GameEntity> defenders = new ArrayList<>();
            for (GameEntity ge : combat.getDefenders()) defenders.add(ge);
            List<Card> able = new ArrayList<>();
            JsonArray opts = new JsonArray();
            for (Card c : attacker.getCreaturesInPlay()) {
                JsonArray can = new JsonArray();
                for (GameEntity d : defenders) if (CombatUtil.canAttack(c, d)) can.add(id(d));
                if (can.isEmpty()) continue;
                able.add(c);
                JsonObject o = Views.card(c, false);
                o.add("defenders", can);
                opts.add(o);
            }
            JsonObject ctx = new JsonObject();
            ctx.add("defenders", ids(defenders));
            return spec(opts, 0, able.size(), ctx, ch -> {
                if (!ch.isJsonArray()) throw new IllegalArgumentException("expected a list of {attacker, defender}");
                List<Card> added = new ArrayList<>();
                try {
                    for (JsonElement e : ch.getAsJsonArray()) {
                        JsonObject o = e.getAsJsonObject();
                        Card c = find(able, o.get("attacker"));
                        if (added.contains(c)) throw new IllegalArgumentException(c + " attacks twice");
                        GameEntity d = o.has("defender") && !o.get("defender").isJsonNull()
                                ? find(defenders, o.get("defender")) : defaultDefender(defenders);
                        if (!CombatUtil.canAttack(c, d)) throw new IllegalArgumentException(c + " can't attack " + d);
                        combat.addAttacker(c, d);
                        added.add(c);
                    }
                    if (!CombatUtil.validateAttackers(combat)) {
                        throw new IllegalArgumentException("Forge rejects this attack (attack requirements or restrictions)");
                    }
                } catch (RuntimeException ex) {
                    for (Card c : added) combat.removeFromCombat(c);
                    throw ex;
                }
                return combat;
            });
        });
    }

    private static GameEntity defaultDefender(List<GameEntity> defenders) {
        for (GameEntity ge : defenders) if (ge instanceof Player) return ge;
        return defenders.get(0);
    }

    @Override
    public void declareBlockers(Player defender, Combat combat) {
        if (!live()) {
            super.declareBlockers(defender, combat);
            return;
        }
        bridge.decide(player, "block", () -> {
            super.declareBlockers(defender, combat);
            return combat;
        }, cb -> {
            JsonArray a = new JsonArray();
            for (Card b : cb.getAllBlockers()) {
                if (b.getController() != defender) continue;
                for (Card att : cb.getAttackersBlockedBy(b)) {
                    JsonObject o = new JsonObject();
                    o.addProperty("blocker", Views.name(b) + "#" + b.getId());
                    o.addProperty("attacker", Views.name(att) + "#" + att.getId());
                    a.add(o);
                }
            }
            return a;
        }, () -> {
            List<Card> attackers = new ArrayList<>(combat.getAttackers());
            List<Card> able = new ArrayList<>();
            JsonArray opts = new JsonArray();
            for (Card b : defender.getCreaturesInPlay()) {
                JsonArray can = new JsonArray();
                for (Card att : attackers) if (CombatUtil.canBlock(att, b, combat)) can.add(att.getId());
                if (can.isEmpty()) continue;
                able.add(b);
                JsonObject o = Views.card(b, false);
                o.add("can_block", can);
                opts.add(o);
            }
            JsonObject ctx = new JsonObject();
            ctx.add("attackers", Views.combat(getGame()));
            return spec(opts, 0, able.size(), ctx, ch -> {
                if (!ch.isJsonArray()) throw new IllegalArgumentException("expected a list of {blocker, attacker}");
                List<Card> added = new ArrayList<>();
                try {
                    for (JsonElement e : ch.getAsJsonArray()) {
                        JsonObject o = e.getAsJsonObject();
                        Card b = find(able, o.get("blocker"));
                        Card att = find(attackers, o.get("attacker"));
                        if (!CombatUtil.canBlock(att, b, combat)) throw new IllegalArgumentException(b + " can't block " + att);
                        combat.addBlocker(att, b);
                        added.add(b);
                    }
                    String err = CombatUtil.validateBlocks(combat, defender);
                    if (err != null) throw new IllegalArgumentException("Forge rejects these blocks: " + err);
                } catch (RuntimeException ex) {
                    for (Card b : added) combat.undoBlockingAssignment(b);
                    throw ex;
                }
                return combat;
            });
        });
    }

    // ------------------------------------------------------------------ choose cards / entities

    private <T extends GameEntity> List<T> chooseEntities(String effect, Iterable<T> pool, int min, int max, SpellAbility sa,
                                                          String prompt, Supplier<List<T>> ai) {
        List<T> poolList = new ArrayList<>();
        for (T t : pool) poolList.add(t);
        int mx = Math.min(max, poolList.size());
        int mn = Math.min(min, mx);
        return bridge.decide(player, "choose_cards", ai, BridgeController::named, () -> {
            JsonObject ctx = source(sa);
            ctx.addProperty("effect", effect);
            if (prompt != null) ctx.addProperty("prompt", prompt);
            return spec(entityOptions(poolList), mn, mx, ctx, c -> pickList(poolList, c, mn, mx));
        });
    }

    private static List<Card> list(CardCollectionView v) {
        List<Card> l = new ArrayList<>();
        if (v != null) for (Card c : v) l.add(c);
        return l;
    }

    @Override
    public CardCollectionView chooseCardsForEffect(CardCollectionView sourceList, SpellAbility sa, String title, int min, int max,
                                                   boolean isOptional, Map<String, Object> params) {
        if (!live() || sourceList.isEmpty()) return super.chooseCardsForEffect(sourceList, sa, title, min, max, isOptional, params);
        return new CardCollection(chooseEntities("choose", sourceList, isOptional ? 0 : min, max, sa, title,
                () -> list(super.chooseCardsForEffect(sourceList, sa, title, min, max, isOptional, params))));
    }

    @Override
    public <T extends GameEntity> T chooseSingleEntityForEffect(FCollectionView<T> optionList, DelayedReveal delayedReveal, SpellAbility sa,
                                                                String title, boolean isOptional, Player targetedPlayer, Map<String, Object> params) {
        if (!live() || optionList.isEmpty() || (optionList.size() == 1 && !isOptional)) {
            if (!live()) return super.chooseSingleEntityForEffect(optionList, delayedReveal, sa, title, isOptional, targetedPlayer, params);
            return report("choose_cards", () -> super.chooseSingleEntityForEffect(optionList, delayedReveal, sa, title, isOptional, targetedPlayer, params),
                    t -> t == null ? JsonNull.INSTANCE : named(List.of(t)));
        }
        List<T> r = chooseEntities("choose_one", optionList, isOptional ? 0 : 1, 1, sa, title, () -> {
            T t = super.chooseSingleEntityForEffect(optionList, delayedReveal, sa, title, isOptional, targetedPlayer, params);
            List<T> l = new ArrayList<>();
            if (t != null) l.add(t);
            return l;
        });
        return r.isEmpty() ? null : r.get(0);
    }

    @Override
    public <T extends GameEntity> List<T> chooseEntitiesForEffect(FCollectionView<T> optionList, int min, int max, DelayedReveal delayedReveal,
                                                                  SpellAbility sa, String title, Player targetedPlayer, Map<String, Object> params) {
        if (!live() || optionList.isEmpty()) return super.chooseEntitiesForEffect(optionList, min, max, delayedReveal, sa, title, targetedPlayer, params);
        return chooseEntities("choose", optionList, min, max, sa, title,
                () -> super.chooseEntitiesForEffect(optionList, min, max, delayedReveal, sa, title, targetedPlayer, params));
    }

    @Override
    public CardCollectionView choosePermanentsToSacrifice(SpellAbility sa, int min, int max, CardCollectionView validTargets, String message) {
        if (!live() || validTargets.isEmpty()) return super.choosePermanentsToSacrifice(sa, min, max, validTargets, message);
        return new CardCollection(chooseEntities("sacrifice", validTargets, min, max, sa, message,
                () -> list(super.choosePermanentsToSacrifice(sa, min, max, validTargets, message))));
    }

    @Override
    public CardCollectionView choosePermanentsToDestroy(SpellAbility sa, int min, int max, CardCollectionView validTargets, String message) {
        if (!live() || validTargets.isEmpty()) return super.choosePermanentsToDestroy(sa, min, max, validTargets, message);
        return new CardCollection(chooseEntities("destroy", validTargets, min, max, sa, message,
                () -> list(super.choosePermanentsToDestroy(sa, min, max, validTargets, message))));
    }

    @Override
    public CardCollection chooseCardsToDiscardFrom(Player p, SpellAbility sa, CardCollection validCards, int min, int max,
                                                   CardCollectionView visibleToChooser) {
        if (!live() || validCards.isEmpty()) return super.chooseCardsToDiscardFrom(p, sa, validCards, min, max, visibleToChooser);
        CardCollection pool = new CardCollection(validCards);
        return new CardCollection(chooseEntities("discard", pool, min, max, sa, null,
                () -> list(super.chooseCardsToDiscardFrom(p, sa, new CardCollection(pool), min, max, visibleToChooser))));
    }

    @Override
    public CardCollectionView chooseCardsToDiscardToMaximumHandSize(int numDiscard) {
        if (!live() || numDiscard <= 0) return super.chooseCardsToDiscardToMaximumHandSize(numDiscard);
        CardCollection hand = new CardCollection(player.getCardsIn(ZoneType.Hand));
        return new CardCollection(chooseEntities("discard_to_hand_size", hand, numDiscard, numDiscard, null, null,
                () -> list(super.chooseCardsToDiscardToMaximumHandSize(numDiscard))));
    }

    // ------------------------------------------------------------------ scry / surveil

    private ImmutablePair<CardCollection, CardCollection> arrange(String kind, String rest, CardCollection topN,
                                                                  Supplier<ImmutablePair<CardCollection, CardCollection>> ai) {
        CardCollection pool = new CardCollection(topN);
        return bridge.decide(player, kind, ai, p -> {
            JsonObject o = new JsonObject();
            o.add("top", named(p.getLeft()));
            o.add(rest, named(p.getRight()));
            return o;
        }, () -> spec(entityOptions(pool), pool.size(), pool.size(), new JsonObject(), c -> {
            JsonObject o = c.getAsJsonObject();
            List<Card> top = o.has("top") ? pickList(pool, o.get("top"), 0, pool.size()) : new ArrayList<>();
            List<Card> other = o.has(rest) ? pickList(pool, o.get(rest), 0, pool.size()) : new ArrayList<>();
            Set<Card> all = new HashSet<>(top);
            all.addAll(other);
            if (all.size() != pool.size() || top.size() + other.size() != pool.size()) {
                throw new IllegalArgumentException("put each card exactly once into top or " + rest);
            }
            return ImmutablePair.of(new CardCollection(top), new CardCollection(other));
        }));
    }

    @Override
    public ImmutablePair<CardCollection, CardCollection> arrangeForScry(CardCollection topN) {
        if (!live() || topN.isEmpty()) return super.arrangeForScry(topN);
        return arrange("scry", "bottom", topN, () -> super.arrangeForScry(topN));
    }

    @Override
    public ImmutablePair<CardCollection, CardCollection> arrangeForSurveil(CardCollection topN) {
        if (!live() || topN.isEmpty()) return super.arrangeForSurveil(topN);
        return arrange("surveil", "graveyard", topN, () -> super.arrangeForSurveil(topN));
    }

    // ------------------------------------------------------------------ modes, confirmations

    @Override
    public List<AbilitySub> chooseModeForAbility(SpellAbility sa, List<AbilitySub> possible, int min, int num, boolean allowRepeat) {
        if (!bridge.liveKind(getGame(), "mode") || possible == null || possible.isEmpty()) {
            return super.chooseModeForAbility(sa, possible, min, num, allowRepeat);
        }
        return bridge.decide(player, "mode", () -> super.chooseModeForAbility(sa, possible, min, num, allowRepeat), l -> {
            JsonArray a = new JsonArray();
            if (l != null) for (AbilitySub s : l) a.add(possible.indexOf(s));
            return a;
        }, () -> {
            JsonArray opts = new JsonArray();
            for (int i = 0; i < possible.size(); i++) {
                JsonObject o = new JsonObject();
                o.addProperty("id", i);
                o.addProperty("text", possible.get(i).getDescription().isEmpty() ? possible.get(i).toString() : possible.get(i).getDescription());
                opts.add(o);
            }
            JsonObject ctx = source(sa);
            ctx.addProperty("repeat", allowRepeat);
            int mx = allowRepeat ? num : Math.min(num, possible.size());
            int mn = Math.min(min, mx);
            return spec(opts, mn, mx, ctx, c -> {
                List<AbilitySub> out = new ArrayList<>();
                List<Integer> seen = new ArrayList<>();
                for (JsonElement e : c.getAsJsonArray()) {
                    int i = e.getAsInt();
                    if (i < 0 || i >= possible.size()) throw new IllegalArgumentException("no mode " + i);
                    if (!allowRepeat && seen.contains(i)) throw new IllegalArgumentException("mode " + i + " chosen twice");
                    seen.add(i);
                    out.add(possible.get(i));
                }
                if (out.size() < mn || out.size() > mx) throw new IllegalArgumentException("choose " + mn + ".." + mx + " modes");
                return out;
            });
        });
    }

    private boolean confirm(String what, SpellAbility sa, Card card, String prompt, Supplier<Boolean> ai) {
        return bridge.decide(player, "confirm", ai, JsonPrimitive::new, () -> {
            JsonArray opts = new JsonArray();
            opts.add(true);
            opts.add(false);
            JsonObject ctx = source(sa);
            if (sa == null && card != null) {
                ctx.addProperty("source", Views.name(card));
                ctx.addProperty("source_id", card.getId());
            }
            ctx.addProperty("what", what);
            if (prompt != null) ctx.addProperty("prompt", prompt);
            return spec(opts, 1, 1, ctx, c -> c.getAsBoolean());
        });
    }

    @Override
    public boolean confirmAction(SpellAbility sa, PlayerActionConfirmMode mode, String message, List<String> options, Card cardToShow,
                                 Map<String, Object> params) {
        if (!live()) return super.confirmAction(sa, mode, message, options, cardToShow, params);
        return confirm("action" + (mode == null ? "" : ":" + mode.name()), sa, cardToShow, message,
                () -> super.confirmAction(sa, mode, message, options, cardToShow, params));
    }

    @Override
    public boolean confirmTrigger(WrappedAbility wrapper) {
        if (!live() || wrapper.isMandatory()) return super.confirmTrigger(wrapper);
        return confirm("trigger", wrapper.getWrappedAbility(), wrapper.getHostCard(), wrapper.toString(), () -> super.confirmTrigger(wrapper));
    }

    @Override
    public boolean confirmPayment(CostPart costPart, String prompt, SpellAbility sa) {
        if (!live()) return super.confirmPayment(costPart, prompt, sa);
        return confirm("payment", sa, null, prompt == null ? String.valueOf(costPart) : prompt, () -> super.confirmPayment(costPart, prompt, sa));
    }

    @Override
    public boolean confirmReplacementEffect(ReplacementEffect replacementEffect, SpellAbility effectSA, GameEntity affected, String question) {
        if (!live()) return super.confirmReplacementEffect(replacementEffect, effectSA, affected, question);
        return confirm("replacement", effectSA, replacementEffect.getHostCard(), question,
                () -> super.confirmReplacementEffect(replacementEffect, effectSA, affected, question));
    }

    // ------------------------------------------------------------------ reported only

    @Override
    public int chooseNumber(SpellAbility sa, String title, int min, int max) {
        if (!live()) return super.chooseNumber(sa, title, min, max);
        return report("number", () -> super.chooseNumber(sa, title, min, max), JsonPrimitive::new);
    }

    @Override
    public int chooseNumber(SpellAbility sa, String title, int min, int max, Map<String, Object> params) {
        if (!live()) return super.chooseNumber(sa, title, min, max, params);
        return report("number", () -> super.chooseNumber(sa, title, min, max, params), JsonPrimitive::new);
    }

    @Override
    public byte chooseColor(String message, SpellAbility sa, ColorSet colors) {
        if (!live()) return super.chooseColor(message, sa, colors);
        return report("color", () -> super.chooseColor(message, sa, colors), b -> new JsonPrimitive(forge.card.MagicColor.toLongString(b)));
    }

    @Override
    public String chooseSomeType(String kindOfType, SpellAbility sa, java.util.Collection<String> validTypes, boolean isOptional) {
        if (!live()) return super.chooseSomeType(kindOfType, sa, validTypes, isOptional);
        return report("type", () -> super.chooseSomeType(kindOfType, sa, validTypes, isOptional), s -> s == null ? JsonNull.INSTANCE : new JsonPrimitive(s));
    }

    @Override
    public boolean chooseBinary(SpellAbility sa, String question, BinaryChoiceType kindOfChoice, Map<String, Object> params) {
        if (!live()) return super.chooseBinary(sa, question, kindOfChoice, params);
        return report("binary", () -> super.chooseBinary(sa, question, kindOfChoice, params), JsonPrimitive::new);
    }

    @Override
    public boolean payCostToPreventEffect(Cost cost, SpellAbility sa, boolean alreadyPaid, FCollectionView<Player> allPayers) {
        if (!live()) return super.payCostToPreventEffect(cost, sa, alreadyPaid, allPayers);
        return report("pay_unless", () -> super.payCostToPreventEffect(cost, sa, alreadyPaid, allPayers), JsonPrimitive::new);
    }

    @Override
    public CardCollection orderBlockers(Card attacker, CardCollection blockers) {
        if (!live()) return super.orderBlockers(attacker, blockers);
        return report("order_blockers", () -> super.orderBlockers(attacker, blockers), BridgeController::named);
    }

    @Override
    public SpellAbility chooseSingleSpellForEffect(List<SpellAbility> spells, SpellAbility sa, String title, Map<String, Object> params) {
        if (!live()) return super.chooseSingleSpellForEffect(spells, sa, title, params);
        Function<SpellAbility, JsonElement> summary = r -> r == null ? JsonNull.INSTANCE : new JsonPrimitive(r.toString());
        if (spells == null || spells.size() < 2) {
            return report("choose_spell", () -> super.chooseSingleSpellForEffect(spells, sa, title, params), summary);
        }
        List<SpellAbility> pool = new ArrayList<>(spells);
        return bridge.decide(player, "choose_spell", () -> super.chooseSingleSpellForEffect(spells, sa, title, params), summary, () -> {
            JsonArray opts = new JsonArray();
            for (int i = 0; i < pool.size(); i++) {
                SpellAbility o = pool.get(i);
                JsonObject x = new JsonObject();
                x.addProperty("id", i);
                x.addProperty("card", o.getHostCard() == null ? null : Views.name(o.getHostCard()));
                x.addProperty("text", o.toString());
                opts.add(x);
            }
            JsonObject ctx = source(sa);
            if (title != null) ctx.addProperty("prompt", title);
            return spec(opts, 1, 1, ctx, c -> {
                int i = c.getAsInt();
                if (i < 0 || i >= pool.size()) throw new IllegalArgumentException("no option " + i);
                return pool.get(i);
            });
        });
    }

    // ------------------------------------------------------------------ combat damage

    private static final String DIVIDE_AS_CHOOSE = "You may assign CARDNAME's combat damage divided as you choose among "
            + "defending player and/or any number of creatures they control.";

    @Override
    public Map<Card, Integer> assignCombatDamage(Card attacker, CardCollectionView blockers, CardCollectionView remaining, int damageDealt,
                                                 GameEntity defender, boolean overrideOrder) {
        if (!live()) return super.assignCombatDamage(attacker, blockers, remaining, damageDealt, defender, overrideOrder);
        Function<Map<Card, Integer>, JsonElement> summary = m -> {
            JsonObject o = new JsonObject();
            if (m != null) {
                for (Map.Entry<Card, Integer> e : m.entrySet()) {
                    o.addProperty(e.getKey() == null ? "defender" : Views.name(e.getKey()) + "#" + e.getKey().getId(), e.getValue());
                }
            }
            return o;
        };
        Supplier<Map<Card, Integer>> ai = () -> super.assignCombatDamage(attacker, blockers, remaining, damageDealt, defender, overrideOrder);
        List<Card> order = new ArrayList<>();
        for (Card b : blockers) order.add(b);
        boolean divide = overrideOrder && attacker.hasKeyword(DIVIDE_AS_CHOOSE);
        boolean canHitDefender = defender != null && (attacker.hasKeyword(forge.game.keyword.Keyword.TRAMPLE) || divide);
        if (order.isEmpty() || damageDealt <= 0 || (order.size() == 1 && !canHitDefender)) {
            return report("damage_assignment", ai, summary);
        }
        boolean deathtouch = attacker.hasKeyword(forge.game.keyword.Keyword.DEATHTOUCH);
        Map<Card, Integer> lethal = new LinkedHashMap<>();
        for (Card b : order) {
            int l = Math.max(0, b.getLethalDamage());
            lethal.put(b, deathtouch ? Math.min(l, 1) : l);
        }
        return bridge.decide(player, "damage_assignment", ai, summary, () -> {
            JsonArray opts = new JsonArray();
            for (Card b : order) {
                JsonObject o = Views.card(b, false);
                o.addProperty("lethal", lethal.get(b));
                opts.add(o);
            }
            if (canHitDefender) {
                JsonObject o = new JsonObject();
                o.addProperty("id", "player");
                o.addProperty("defender", true);
                o.addProperty("name", defender instanceof Card dc ? Views.name(dc) : defender.getName());
                if (defender instanceof Card dc) o.addProperty("card_id", dc.getId());
                opts.add(o);
            }
            JsonObject ctx = new JsonObject();
            ctx.addProperty("attacker", Views.name(attacker));
            ctx.addProperty("attacker_id", attacker.getId());
            ctx.addProperty("damage", damageDealt);
            ctx.addProperty("ordered", !overrideOrder);
            ctx.addProperty("trample", canHitDefender && !divide);
            ctx.addProperty("divide_as_you_choose", divide);
            ctx.addProperty("deathtouch", deathtouch);
            return spec(opts, damageDealt, damageDealt, ctx, c -> {
                Map<Card, Integer> out = new LinkedHashMap<>();
                int toDefender = 0;
                boolean defenderSeen = false;
                int total = 0;
                for (JsonElement e : c.getAsJsonArray()) {
                    JsonObject o = e.getAsJsonObject();
                    int n = o.get("amount").getAsInt();
                    if (n < 0) throw new IllegalArgumentException("negative amount");
                    JsonElement t = o.get("target");
                    String ts = t == null || t.isJsonNull() ? "" : t.getAsString();
                    boolean isDefender = ts.equals("player") || ts.equals(defender == null ? null : defender.getName())
                            || (defender instanceof Card dc && ts.equals(String.valueOf(dc.getId())));
                    if (isDefender) {
                        if (!canHitDefender) throw new IllegalArgumentException("this attacker can't assign damage to the defender");
                        if (defenderSeen) throw new IllegalArgumentException("defender listed twice");
                        defenderSeen = true;
                        toDefender = n;
                    } else {
                        Card b = find(order, t);
                        if (out.containsKey(b)) throw new IllegalArgumentException(b + " listed twice");
                        out.put(b, n);
                    }
                    total += n;
                }
                if (total != damageDealt) throw new IllegalArgumentException("assign exactly " + damageDealt + " damage, got " + total);
                if (!divide) {
                    if (!overrideOrder) {
                        // damage assignment order: a blocker gets damage only once every earlier one has lethal
                        boolean short_ = false;
                        for (Card b : order) {
                            int n = out.getOrDefault(b, 0);
                            if (short_ && n > 0) {
                                throw new IllegalArgumentException(b + " is later in the damage order than a blocker without lethal damage");
                            }
                            if (n < lethal.get(b)) short_ = true;
                        }
                    }
                    if (toDefender > 0) {
                        for (Card b : order) {
                            if (out.getOrDefault(b, 0) < lethal.get(b)) {
                                throw new IllegalArgumentException("trample: " + b + " needs lethal damage (" + lethal.get(b) + ") first");
                            }
                        }
                    }
                }
                Map<Card, Integer> result = new LinkedHashMap<>();
                for (Map.Entry<Card, Integer> e : out.entrySet()) if (e.getValue() > 0) result.put(e.getKey(), e.getValue());
                if (toDefender > 0) result.put(null, toDefender);
                return result;
            });
        });
    }

    // ------------------------------------------------------------------ mana payment

    /** One mana ability the runner may use: which colors each of its units can be, and how many units it makes. */
    private record ManaSource(Card card, int index, SpellAbility ma, List<String> colors, List<String> fixedUnits, int amount) {}

    /** What a pay_mana answer or Forge's own payment comes to; plan is null once the payment has been made. */
    private record PayOutcome(boolean paid, JsonElement summary, List<Map.Entry<ManaSource, String>> plan) {}

    private static final String[] COLORS = {"W", "U", "B", "R", "G"};

    private static byte colorByte(String c) {
        return switch (c) {
            case "W" -> forge.card.MagicColor.WHITE;
            case "U" -> forge.card.MagicColor.BLUE;
            case "B" -> forge.card.MagicColor.BLACK;
            case "R" -> forge.card.MagicColor.RED;
            case "G" -> forge.card.MagicColor.GREEN;
            case "C" -> (byte) forge.card.mana.ManaAtom.COLORLESS;
            default -> throw new IllegalArgumentException("unknown color " + c);
        };
    }

    private static String unsupported(forge.game.mana.ManaCostBeingPaid cost, SpellAbility sa) {
        if (sa.isOffering() || sa.isEmerge()) return "offering/emerge";
        if (sa.hasParam("ManaConversion") || sa.getMayPlayOption() != null) return "mana conversion";
        for (forge.card.mana.ManaCostShard sh : cost.getUnpaidShards()) {
            if (sh.isPhyrexian()) return "phyrexian";
            if (sh == forge.card.mana.ManaCostShard.X || sh == forge.card.mana.ManaCostShard.COLORED_X) return "unset X";
            if (sh.isOr2Generic()) return "2/color hybrid";
            if (sh.isSnow()) return "snow";
        }
        return null;
    }

    /** Untapped sources whose mana abilities cost nothing but tapping, sacrificing or the like (no mana). */
    private List<ManaSource> manaSources(SpellAbility paidFor) {
        List<ManaSource> out = new ArrayList<>();
        for (Card c : ComputerUtilMana.getAvailableManaSources(player, true)) {
            int index = 0;
            for (SpellAbility ma : ComputerUtilMana.getAIPlayableMana(c)) {
                int i = index++;
                if (ma.getPayCosts().hasManaCost()) continue;
                ma.setActivatingPlayer(player);
                if (!ma.canPlay() || !ComputerUtilCost.canPayCost(ma, player, false)) continue;
                forge.game.spellability.AbilityManaPart mp = ma.getManaPart();
                if (mp == null || !mp.meetsManaRestrictions(paidFor)) continue;
                int amount = Math.max(1, ma.amountOfManaGenerated(true));
                List<String> colors = new ArrayList<>();
                List<String> fixed = null;
                if (mp.isAnyMana()) {
                    colors.addAll(List.of(COLORS));
                } else if (mp.isComboMana()) {
                    for (String t : mp.getComboColors(ma).split(" ")) if (List.of("W", "U", "B", "R", "G", "C").contains(t)) colors.add(t);
                } else {
                    String produced;
                    try {
                        produced = mp.mana(ma);
                    } catch (RuntimeException e) {
                        continue;
                    }
                    List<String> units = new ArrayList<>();
                    for (String t : produced.trim().split(" ")) {
                        if (t.isEmpty()) continue;
                        if (t.matches("\\d+")) {
                            for (int k = Integer.parseInt(t); k > 0; k--) units.add("C");
                        } else if (List.of("W", "U", "B", "R", "G", "C").contains(t)) {
                            units.add(t);
                        } else {
                            units = null;
                            break;
                        }
                    }
                    if (units == null || units.isEmpty()) continue;
                    fixed = units;
                    amount = units.size();
                    for (String u : units) if (!colors.contains(u)) colors.add(u);
                }
                if (colors.isEmpty()) continue;
                out.add(new ManaSource(c, i, ma, colors, fixed, amount));
            }
        }
        return out;
    }

    /** Do these units pay every shard, and is every source needed for that (no source can be left out)? */
    private static boolean exactCover(List<forge.card.mana.ManaCostShard> shards, List<List<String>> unitsBySource, SpellAbility paidFor,
                                      List<ManaSource> srcs) {
        if (!covers(shards, unitsBySource, -1, paidFor, srcs)) return false;
        for (int s = 0; s < unitsBySource.size(); s++) {
            if (covers(shards, unitsBySource, s, paidFor, srcs)) return false;
        }
        return true;
    }

    private static boolean covers(List<forge.card.mana.ManaCostShard> shards, List<List<String>> unitsBySource, int skip, SpellAbility paidFor,
                                  List<ManaSource> srcs) {
        List<int[]> units = new ArrayList<>(); // {source index, color byte}
        for (int s = 0; s < unitsBySource.size(); s++) {
            if (s == skip) continue;
            for (String u : unitsBySource.get(s)) units.add(new int[] {s, colorByte(u)});
        }
        int n = shards.size();
        int[] shardOwner = new int[n];
        java.util.Arrays.fill(shardOwner, -1);
        for (int u = 0; u < units.size(); u++) {
            augment(u, units, shards, shardOwner, new boolean[n], paidFor, srcs);
        }
        for (int o : shardOwner) if (o < 0) return false;
        return true;
    }

    private static boolean augment(int u, List<int[]> units, List<forge.card.mana.ManaCostShard> shards, int[] owner, boolean[] seen,
                                   SpellAbility paidFor, List<ManaSource> srcs) {
        byte color = (byte) units.get(u)[1];
        forge.game.spellability.AbilityManaPart mp = srcs.get(units.get(u)[0]).ma().getManaPart();
        for (int sh = 0; sh < shards.size(); sh++) {
            if (seen[sh]) continue;
            forge.card.mana.ManaCostShard shard = shards.get(sh);
            boolean fits = shard == forge.card.mana.ManaCostShard.GENERIC
                    || (shard == forge.card.mana.ManaCostShard.COLORLESS ? color == forge.card.mana.ManaAtom.COLORLESS
                        : color != forge.card.mana.ManaAtom.COLORLESS && shard.canBePaidWithManaOfColor(color));
            if (!fits || !mp.meetsSpellAndShardRestrictions(paidFor, shard, color)) continue;
            seen[sh] = true;
            if (owner[sh] < 0 || augment(owner[sh], units, shards, owner, seen, paidFor, srcs)) {
                owner[sh] = u;
                return true;
            }
        }
        return false;
    }

    private static JsonArray paidWith(List<forge.game.mana.Mana> mana, int from) {
        JsonArray a = new JsonArray();
        for (int i = from; i < mana.size(); i++) {
            forge.game.mana.Mana m = mana.get(i);
            Card src = m.getSourceCard();
            a.add((src == null ? "pool" : Views.name(src) + "#" + src.getId()) + ":" + forge.card.MagicColor.toShortString(m.getColor()));
        }
        return a;
    }

    @Override
    public boolean payManaCost(forge.card.mana.ManaCost toPay, forge.game.cost.CostPartMana costPartMana, SpellAbility sa, String prompt,
                               forge.game.mana.ManaConversionMatrix matrix, boolean effect) {
        if (!bridge.liveKind(getGame(), "pay_mana") || toPay == null || toPay.isZero()) {
            return super.payManaCost(toPay, costPartMana, sa, prompt, matrix, effect);
        }
        List<forge.game.mana.Mana> spent = sa.getPayingMana();
        int before = spent.size();
        Supplier<PayOutcome> ai = () -> {
            int b = spent.size();
            boolean ok = super.payManaCost(toPay, costPartMana, sa, prompt, matrix, effect);
            JsonObject o = new JsonObject();
            o.addProperty("cost", toPay.toString());
            o.add("paid_with", paidWith(spent, b));
            if (!ok) o.addProperty("failed", true);
            return new PayOutcome(ok, o, null);
        };
        Function<PayOutcome, JsonElement> summary = PayOutcome::summary;
        if (!bridge.handedOff(player, "pay_mana")) {
            return bridge.decide(player, "pay_mana", ai, summary, null).paid();
        }
        forge.game.mana.ManaCostBeingPaid cost = ComputerUtilMana.calculateManaCost(new Cost(toPay, effect), sa, player, false, 0, effect);
        String why = unsupported(cost, sa);
        forge.game.mana.ManaPool pool = player.getManaPool();
        if (why == null && !pool.isEmpty()) {
            // floating mana is spent first, as Forge's AI does
            pool.payManaCostFromPool(cost, sa, false, spent);
        }
        if (cost.isPaid()) {
            JsonObject o = new JsonObject();
            o.addProperty("cost", toPay.toString());
            o.add("paid_with", paidWith(spent, before));
            bridge.record(player, "pay_mana", o, false);
            return true;
        }
        List<ManaSource> srcs = why == null ? manaSources(sa) : List.of();
        if (why != null || srcs.isEmpty()) {
            PayOutcome r = bridge.ai(() -> {
                int b = spent.size();
                boolean ok = ComputerUtilMana.payManaCost(cost, sa, player, effect);
                JsonObject o = new JsonObject();
                o.addProperty("cost", toPay.toString());
                o.add("paid_with", paidWith(spent, b));
                o.addProperty("not_handed_off", why == null ? "no mana sources to choose from" : why);
                if (!ok) o.addProperty("failed", true);
                return new PayOutcome(ok, o, null);
            });
            bridge.record(player, "pay_mana", r.summary(), false);
            return r.paid();
        }
        List<forge.card.mana.ManaCostShard> shards = cost.getUnpaidShards();
        Supplier<PayOutcome> aiRest = () -> {
            int b = spent.size();
            boolean ok = ComputerUtilMana.payManaCost(cost, sa, player, effect);
            JsonObject o = new JsonObject();
            o.addProperty("cost", toPay.toString());
            o.add("paid_with", paidWith(spent, before));
            if (!ok) o.addProperty("failed", true);
            return new PayOutcome(ok, o, null);
        };
        PayOutcome out = bridge.decide(player, "pay_mana", aiRest, summary, () -> {
            JsonArray opts = new JsonArray();
            Map<Integer, JsonObject> byCard = new LinkedHashMap<>();
            for (ManaSource m : srcs) {
                JsonObject o = byCard.computeIfAbsent(m.card().getId(), k -> {
                    JsonObject x = Views.card(m.card(), false);
                    x.add("abilities", new JsonArray());
                    opts.add(x);
                    return x;
                });
                JsonObject ab = new JsonObject();
                ab.addProperty("ability", m.index());
                JsonArray cs = new JsonArray();
                for (String c : m.colors()) cs.add(c);
                ab.add("colors", cs);
                ab.addProperty("amount", m.amount());
                if (m.fixedUnits() != null && m.colors().size() > 1) ab.addProperty("fixed", true);
                if (!m.ma().getPayCosts().hasTapCost() || m.ma().getPayCosts().getCostParts().size() > 1) {
                    ab.addProperty("cost", m.ma().getPayCosts().toSimpleString());
                }
                o.getAsJsonArray("abilities").add(ab);
            }
            JsonObject ctx = source(sa);
            ctx.addProperty("cost", cost.toString());
            JsonArray sh = new JsonArray();
            for (forge.card.mana.ManaCostShard x : shards) sh.add(x == forge.card.mana.ManaCostShard.GENERIC ? "1" : x.toShortString());
            ctx.add("shards", sh);
            if (!before0(spent, before)) ctx.add("from_pool", paidWith(spent, before));
            return spec(opts, 1, shards.size(), ctx, c -> new PayOutcome(true, null, parsePayment(c, srcs, shards, sa)));
        });
        if (out.plan() == null) return out.paid();
        // the runner's tapping, as Forge's AI activates a mana ability while paying
        JsonArray used = new JsonArray();
        for (Map.Entry<ManaSource, String> e : out.plan()) {
            ManaSource m = e.getKey();
            SpellAbility ma = m.ma();
            ma.setActivatingPlayer(player);
            if (m.fixedUnits() == null) ma.getManaPart().setExpressChoice(e.getValue());
            forge.game.cost.CostPayment pay = new forge.game.cost.CostPayment(ma.getPayCosts(), ma);
            if (!pay.payComputerCosts(new forge.ai.AiCostDecision(player, ma, effect, true))) {
                ma.getManaPart().clearExpressChoice();
                continue;
            }
            getGame().getStack().addAndUnfreeze(ma);
            pool.payManaFromAbility(sa, cost, ma);
            ma.getManaPart().clearExpressChoice();
            used.add(Views.name(m.card()) + "#" + m.card().getId() + ":" + e.getValue());
        }
        if (!cost.isPaid()) {
            // shouldn't happen after validation; Forge pays what is left rather than leave the cost half paid
            PayOutcome rest = bridge.ai(aiRest);
            JsonObject o = new JsonObject();
            o.addProperty("cost", toPay.toString());
            o.add("runner_tapped", used);
            o.add("forge_completed", rest.summary());
            bridge.record(player, "pay_mana", o, false);
            return rest.paid();
        }
        return true;
    }

    private static boolean before0(List<forge.game.mana.Mana> spent, int before) {
        return spent.size() == before;
    }

    private List<Map.Entry<ManaSource, String>> parsePayment(JsonElement c, List<ManaSource> srcs, List<forge.card.mana.ManaCostShard> shards,
                                                            SpellAbility sa) {
        if (c == null || !c.isJsonArray()) throw new IllegalArgumentException("expected a list of {source, color} or source ids");
        List<Map.Entry<ManaSource, String>> plan = new ArrayList<>();
        List<List<String>> units = new ArrayList<>();
        List<ManaSource> chosen = new ArrayList<>();
        Set<Card> usedCards = new HashSet<>();
        for (JsonElement e : c.getAsJsonArray()) {
            JsonElement idEl;
            String color = null;
            Integer ability = null;
            if (e.isJsonObject()) {
                JsonObject o = e.getAsJsonObject();
                idEl = o.get("source");
                if (o.has("color") && !o.get("color").isJsonNull()) color = o.get("color").getAsString().toUpperCase();
                if (o.has("ability") && !o.get("ability").isJsonNull()) ability = o.get("ability").getAsInt();
            } else {
                idEl = e;
            }
            if (idEl == null) throw new IllegalArgumentException("missing source");
            int id;
            try {
                id = idEl.getAsInt();
            } catch (RuntimeException ex) {
                throw new IllegalArgumentException(idEl + " is not a mana source id");
            }
            List<ManaSource> cands = new ArrayList<>();
            for (ManaSource m : srcs) if (m.card().getId() == id && (ability == null || m.index() == ability)) cands.add(m);
            if (cands.isEmpty()) throw new IllegalArgumentException(id + " is not an available mana source");
            if (!usedCards.add(cands.get(0).card())) throw new IllegalArgumentException(id + " used twice");
            ManaSource pick = null;
            for (ManaSource m : cands) {
                if (color == null ? m.colors().size() == 1 || m.fixedUnits() != null : m.colors().contains(color)) {
                    pick = m;
                    break;
                }
            }
            if (pick == null) {
                throw new IllegalArgumentException(color == null ? id + " can make several colors: say which"
                        : id + " can't make " + color);
            }
            String col = color != null ? color : pick.colors().get(0);
            List<String> u = new ArrayList<>();
            if (pick.fixedUnits() != null) {
                u.addAll(pick.fixedUnits());
            } else {
                for (int k = 0; k < pick.amount(); k++) u.add(col);
            }
            units.add(u);
            chosen.add(pick);
            plan.add(Map.entry(pick, col));
        }
        if (plan.isEmpty()) throw new IllegalArgumentException("choose at least one source");
        if (!exactCover(shards, units, sa, chosen)) {
            throw new IllegalArgumentException("these sources don't pay " + shards + " exactly (each source must be needed)");
        }
        return plan;
    }
}
