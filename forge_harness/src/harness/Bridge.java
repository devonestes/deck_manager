package harness;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.function.Supplier;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import forge.deck.Deck;
import forge.game.Game;
import forge.game.GameEndReason;
import forge.game.GameRules;
import forge.game.GameType;
import forge.game.Match;
import forge.game.phase.PhaseHandler;
import forge.game.player.Player;
import forge.game.player.RegisteredPlayer;
import forge.item.PaperCard;
import forge.StaticData;
import forge.util.MyRandom;

/**
 * Protocol v2: a whole constructed game, every decision handed out or reported. Forge's game loop runs on its own
 * thread ("Game-bridge"; Forge checks the name). A {@link BridgeController} asks {@link #decide} for every decision
 * of a kind the runner wants: the game thread then parks, builds the event (decision, the player's view, the
 * decisions Forge made since the last event) and waits for an answer. Decisions the runner doesn't want are answered
 * by Forge's AI on the spot and only recorded.
 */
final class Bridge {
    static final List<String> KINDS = List.of("mulligan", "bottom", "priority", "targets", "attack", "block",
            "choose_cards", "scry", "surveil", "mode", "x_value", "confirm", "pay_mana", "damage_assignment", "trigger_order",
            "choose_spell");
    private static final long WAIT_SECONDS = 900;

    /** Thrown on the game thread to end the game; an Error so Forge's catch (Exception) blocks let it through. */
    static final class Abort extends Error {
        Abort() { super("aborted", null, false, false); }
    }

    /** Parses an answer; throws IllegalArgumentException (message goes to the runner) when it is not legal. */
    interface Parser<T> { T parse(JsonElement choice); }

    /** What the runner is asked: built only when the decision is actually handed off. */
    record Spec<T>(JsonArray options, int min, int max, JsonObject context, Parser<T> parser) {}

    private sealed interface Msg permits Answer, Query, Stop {}
    private record Answer(int id, JsonElement choice, boolean forge) implements Msg {}
    private record Query(Supplier<JsonObject> fn) implements Msg {}
    private record Stop() implements Msg {}
    /** reply: an answer to a request that leaves the decision open; otherwise a game event. */
    private record Event(boolean reply, JsonObject json) {}

    private final BlockingQueue<Msg> inbox = new LinkedBlockingQueue<>();
    private final BlockingQueue<Event> outbox = new LinkedBlockingQueue<>();
    private final Map<String, Set<String>> handoff = new HashMap<>();
    private JsonArray auto = new JsonArray();
    private volatile boolean parked;
    private volatile boolean finished;
    private int nextId = 1;
    private int openId = -1;
    private int maxTurns;
    private long deadline;
    private String endNote;

    Game game;
    Thread thread;
    String first;
    int aiDepth; // > 0 while Forge's AI is making a decision: nested decisions stay with the AI, unrecorded

    // ------------------------------------------------------------------ setup

    JsonObject start(JsonObject req) {
        JsonArray players = req.getAsJsonArray("players");
        if (players == null || players.size() != 2) return Json.error("new_game needs exactly two players");
        long seed = req.has("seed") ? req.get("seed").getAsLong() : System.nanoTime();
        MyRandom.setRandom(new Random(seed));
        maxTurns = Json.integer(req, "max_turns", 60);
        deadline = System.currentTimeMillis() + 1000L * Json.integer(req, "max_seconds", 600);

        JsonObject ho = req.has("handoff") ? req.getAsJsonObject("handoff") : new JsonObject();
        List<RegisteredPlayer> rps = new ArrayList<>();
        List<String> names = new ArrayList<>();
        for (JsonElement pe : players) {
            JsonObject pj = pe.getAsJsonObject();
            String name = Json.str(pj, "name", "p" + names.size());
            if (names.contains(name)) return Json.error("duplicate player name " + name);
            names.add(name);
            Deck deck = new Deck(name);
            JsonObject cards = pj.getAsJsonObject("deck");
            if (cards == null) return Json.error("player " + name + " has no deck");
            for (Map.Entry<String, JsonElement> e : cards.entrySet()) {
                PaperCard pc = StaticData.instance().getCommonCards().getCard(e.getKey());
                if (pc == null) return Json.error("Forge has no card named '" + e.getKey() + "'");
                deck.getMain().add(pc.getName(), e.getValue().getAsInt());
            }
            Set<String> kinds = new HashSet<>();
            JsonArray ks = ho.has(name) ? ho.getAsJsonArray(name) : new JsonArray();
            for (JsonElement k : ks) {
                String kind = k.getAsString();
                if (kind.equals("all")) {
                    kinds.addAll(KINDS);
                } else if (!KINDS.contains(kind)) {
                    return Json.error("unknown decision kind '" + kind + "' (known: " + KINDS + ")");
                } else {
                    kinds.add(kind);
                }
            }
            handoff.put(name, kinds);
            RegisteredPlayer rp = new RegisteredPlayer(deck);
            rp.setPlayer(new BridgeLobbyPlayer(name, this, Json.str(pj, "profile", "Default")));
            rps.add(rp);
        }
        first = Json.str(req, "first", "random");
        if (!first.equals("random") && !names.contains(first)) return Json.error("first must be a player name or random");

        // as forge.view.SimulateMatch: a constructed match of one game, the AI controller for both sides
        GameRules rules = new GameRules(GameType.Constructed);
        rules.setAppliedVariants(java.util.EnumSet.of(GameType.Constructed));
        rules.setGamesPerMatch(1);
        Match match = new Match(rules, rps, "bridge");
        game = match.createGame();
        game.setNoGUIUser();
        String mc = Json.str(req, "mc", "off");
        if (!mc.equals("off")) {
            game.AI_FLAT_MONTE_CARLO = true;
            game.AI_FLAT_MONTE_CARLO_MAX = mc.equals("max");
        }

        thread = new Thread(() -> {
            JsonObject end;
            try {
                match.startGame(game);
                end = gameOverEvent();
            } catch (Abort a) {
                end = Json.error("game stopped");
            } catch (Throwable t) {
                t.printStackTrace();
                end = Json.error("game thread crashed: " + t);
                end.addProperty("crashed", true);
                end.add("auto", drainAuto());
            } finally {
                finished = true;
            }
            outbox.add(new Event(false, end));
        }, "Game-bridge");
        thread.setDaemon(true);
        thread.start();
        return awaitEvent();
    }

    void close() {
        if (thread == null || finished) return;
        if (parked) {
            inbox.add(new Stop());
        } else {
            thread.interrupt();
        }
        try {
            thread.join(5000);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    boolean handedOff(Player p, String kind) {
        Set<String> s = handoff.get(p.getName());
        return s != null && s.contains(kind);
    }

    /** True when decisions of this controller belong to the bridge: the real game, on its thread, not mid-AI. */
    boolean live(Game g) {
        return g == game && Thread.currentThread() == thread && aiDepth == 0 && !finished;
    }

    // ------------------------------------------------------------------ game thread

    private int windowDepth = -1;
    private Set<String> windowKinds = Set.of();

    /** Live at aiDepth 0, or inside {@link #aiAllowing} for the kinds it lets through. */
    boolean liveKind(Game g, String kind) {
        return g == game && Thread.currentThread() == thread && !finished
                && (aiDepth == 0 || (aiDepth == windowDepth && windowKinds.contains(kind)));
    }

    /**
     * Like {@link #ai}, except that decisions of the given kinds made directly by this AI step stay live, e.g. the
     * mode of a trigger the AI puts on the stack, or the mana payment of a spell the AI chose to cast.
     */
    <T> T aiAllowing(Set<String> kinds, Supplier<T> s) {
        int savedDepth = windowDepth;
        Set<String> savedKinds = windowKinds;
        windowDepth = aiDepth + 1;
        windowKinds = kinds;
        try {
            return ai(s);
        } finally {
            windowDepth = savedDepth;
            windowKinds = savedKinds;
        }
    }

    /** Runs Forge's AI for a decision; anything the AI asks along the way stays with the AI. */
    <T> T ai(Supplier<T> s) {
        aiDepth++;
        try {
            return s.get();
        } finally {
            aiDepth--;
        }
    }

    void record(Player p, String kind, JsonElement choice, boolean requested) {
        JsonObject a = new JsonObject();
        a.addProperty("player", p.getName());
        a.addProperty("kind", kind);
        PhaseHandler ph = game.getPhaseHandler();
        a.addProperty("turn", ph.getTurn());
        a.addProperty("phase", ph.getPhase() == null ? null : ph.getPhase().name());
        a.add("choice", choice);
        if (requested) a.addProperty("forge", true);
        auto.add(a);
        checkLimits();
    }

    private void checkLimits() {
        if (game.isGameOver()) return;
        if (game.getPhaseHandler().getTurn() > maxTurns) {
            endNote = "turn limit " + maxTurns;
            game.setGameOver(GameEndReason.Draw);
        } else if (System.currentTimeMillis() > deadline) {
            endNote = "time limit";
            game.setGameOver(GameEndReason.Draw);
        }
    }

    private JsonArray drainAuto() {
        JsonArray a = auto;
        auto = new JsonArray();
        return a;
    }

    /**
     * One decision. Not handed off: the AI answers and it is recorded. Handed off: the game thread parks until the
     * runner answers (or asks Forge to, with forge:true).
     */
    <T> T decide(Player p, String kind, Supplier<T> aiChoice, Function<T, JsonElement> summary, Supplier<Spec<T>> spec) {
        if (!handedOff(p, kind) || game.isGameOver()) {
            T r = ai(aiChoice);
            record(p, kind, summary.apply(r), false);
            return r;
        }
        checkLimits();
        if (game.isGameOver()) {
            return ai(aiChoice);
        }
        Spec<T> s = spec.get();
        int id = nextId++;
        openId = id;
        JsonObject ev = Json.ok();
        JsonObject d = new JsonObject();
        d.addProperty("id", id);
        d.addProperty("player", p.getName());
        d.addProperty("kind", kind);
        PhaseHandler ph = game.getPhaseHandler();
        d.addProperty("turn", ph.getTurn());
        d.addProperty("phase", ph.getPhase() == null ? null : ph.getPhase().name());
        d.addProperty("active", ph.getPlayerTurn() == null ? null : ph.getPlayerTurn().getName());
        d.add("options", s.options());
        d.addProperty("min", s.min());
        d.addProperty("max", s.max());
        d.add("context", s.context() == null ? new JsonObject() : s.context());
        ev.add("decision", d);
        ev.add("view", Views.observation(game, p));
        ev.add("auto", drainAuto());
        parked = true;
        outbox.add(new Event(false, ev));
        try {
            while (true) {
                Msg m;
                try {
                    m = inbox.take();
                } catch (InterruptedException e) {
                    throw new Abort();
                }
                if (m instanceof Stop) throw new Abort();
                if (m instanceof Query q) {
                    JsonObject r;
                    try {
                        r = q.fn().get();
                    } catch (RuntimeException e) {
                        e.printStackTrace();
                        r = Json.error("exception: " + e);
                    }
                    outbox.add(new Event(true, r));
                    continue;
                }
                Answer a = (Answer) m;
                if (a.id() != id) {
                    outbox.add(new Event(true, Json.error("decision " + id + " is open, not " + a.id())));
                    continue;
                }
                if (a.forge()) {
                    parked = false;
                    T r = ai(aiChoice);
                    record(p, kind, summary.apply(r), true);
                    return r;
                }
                try {
                    T r = s.parser().parse(a.choice());
                    parked = false;
                    return r;
                } catch (RuntimeException e) {
                    String msg = e instanceof IllegalArgumentException || e instanceof IllegalStateException
                            ? e.getMessage() : e.toString();
                    outbox.add(new Event(true, Json.error("invalid " + kind + " choice: " + msg)));
                }
            }
        } finally {
            parked = false;
            openId = -1;
        }
    }

    private JsonObject gameOverEvent() {
        JsonObject o = Json.ok();
        o.addProperty("game_over", true);
        String winner = null;
        String reason = endNote;
        if (game.getOutcome() != null) {
            if (!game.getOutcome().isDraw() && game.getOutcome().getWinningLobbyPlayer() != null) {
                winner = game.getOutcome().getWinningLobbyPlayer().getName();
            }
            if (reason == null && game.getOutcome().getWinCondition() != null) {
                reason = game.getOutcome().getWinCondition().name();
            }
        }
        o.addProperty("winner", winner);
        o.addProperty("turns", game.getPhaseHandler().getTurn());
        o.addProperty("reason", reason);
        JsonArray losses = new JsonArray();
        for (Player pl : game.getRegisteredPlayers()) {
            if (pl.getOutcome() != null && pl.getOutcome().lossState != null) {
                JsonObject l = new JsonObject();
                l.addProperty("player", pl.getName());
                l.addProperty("loss", pl.getOutcome().lossState.name());
                losses.add(l);
            }
        }
        if (!losses.isEmpty()) o.add("losses", losses);
        o.add("auto", drainAuto());
        return o;
    }

    // ------------------------------------------------------------------ request thread

    private JsonObject awaitEvent() {
        while (true) {
            Event e;
            try {
                e = outbox.poll(WAIT_SECONDS, TimeUnit.SECONDS);
            } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
                return Json.error("interrupted");
            }
            if (e == null) return Json.error("timed out waiting for the game thread (" + WAIT_SECONDS + " s)");
            return e.json();
        }
    }

    JsonObject answer(JsonObject req) {
        if (finished) return Json.error("the game is over");
        if (!parked) return Json.error("no open decision");
        int id = Json.integer(req, "id", -1);
        inbox.add(new Answer(id, req.get("choice"), Json.bool(req, "forge", false)));
        return awaitEvent();
    }

    JsonObject query(Supplier<JsonObject> fn) {
        if (finished || !parked) {
            // the game thread is idle (over) or busy; reading while it runs would race, so only answer when over
            if (finished) return fn.get();
            return Json.error("the game is running; ask while a decision is open");
        }
        inbox.add(new Query(fn));
        return awaitEvent();
    }

    Player player(String name) {
        for (Player p : game.getRegisteredPlayers()) {
            if (p.getName().equals(name)) return p;
        }
        return null;
    }

    JsonObject view(String name) {
        Player p = player(name);
        if (p == null) return Json.error("unknown player " + name);
        return query(() -> {
            JsonObject o = Json.ok();
            o.add("view", Views.observation(game, p));
            return o;
        });
    }

    JsonObject state() {
        return query(() -> {
            JsonObject o = Json.ok();
            o.add("state", Views.full(game));
            o.addProperty("open_decision", openId);
            o.addProperty("game_over", game.isGameOver());
            return o;
        });
    }
}
