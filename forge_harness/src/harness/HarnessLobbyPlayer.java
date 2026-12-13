package harness;

import forge.ai.LobbyPlayerAi;
import forge.game.Game;
import forge.game.player.Player;

/** Lobby player whose in-game controller is a {@link HarnessController}. */
final class HarnessLobbyPlayer extends LobbyPlayerAi {
    private final Session session;
    private final boolean auto;

    HarnessLobbyPlayer(String name, Session session, boolean auto) {
        super(name, null);
        this.session = session;
        this.auto = auto;
        setAiProfile("Default");
    }

    @Override
    public Player createIngamePlayer(Game game, int id) {
        Player p = new Player(getName(), game, id);
        p.setFirstController(new HarnessController(game, p, this, session, auto));
        return p;
    }
}
