package harness;

import forge.ai.LobbyPlayerAi;
import forge.game.Game;
import forge.game.player.Player;

/** Lobby player whose in-game controller is a {@link BridgeController}. */
final class BridgeLobbyPlayer extends LobbyPlayerAi {
    private final Bridge bridge;

    BridgeLobbyPlayer(String name, Bridge bridge, String profile) {
        super(name, null);
        this.bridge = bridge;
        setAiProfile(profile);
    }

    @Override
    public Player createIngamePlayer(Game game, int id) {
        Player p = new Player(getName(), game, id);
        p.setFirstController(new BridgeController(game, p, this, bridge));
        return p;
    }
}
