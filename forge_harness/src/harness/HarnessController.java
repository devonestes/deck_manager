package harness;

import java.util.ArrayList;
import java.util.List;

import forge.LobbyPlayer;
import forge.ai.PlayerControllerAi;
import forge.game.Game;
import forge.game.card.Card;
import forge.game.combat.Combat;
import forge.game.player.Player;
import forge.game.spellability.SpellAbility;
import forge.game.zone.ZoneType;

/**
 * An AI controller whose priority, attack and block decisions are handed to the harness: the game thread parks in
 * {@link Session#park} until the script answers. Every other choice (targets the script left open, scry, mana
 * payment, damage assignment order...) stays with Forge's AI.
 */
final class HarnessController extends PlayerControllerAi {
    /** Park answer meaning "let Forge's AI make this decision". */
    static final Object AI = new Object();

    private final Session session;
    private final boolean auto;

    private SpellAbility scripted;
    /** Outcome of the last scripted play: null when it succeeded, else why it failed. Read after the next park. */
    volatile String lastPlayError;

    HarnessController(Game game, Player p, LobbyPlayer lp, Session session, boolean auto) {
        super(game, p, lp);
        this.session = session;
        this.auto = auto;
    }

    boolean isAuto() {
        return auto;
    }

    @Override
    public List<SpellAbility> chooseSpellAbilityToPlay() {
        if (auto) {
            return super.chooseSpellAbilityToPlay();
        }
        Object answer = session.park(Decision.Kind.PRIORITY, player, null);
        if (answer == AI) {
            return super.chooseSpellAbilityToPlay();
        }
        if (answer instanceof SpellAbility sa) {
            scripted = sa;
            List<SpellAbility> l = new ArrayList<>();
            l.add(sa);
            return l;
        }
        return null; // pass
    }

    @Override
    public boolean playChosenSpellAbility(SpellAbility sa) {
        if (sa != scripted) {
            return super.playChosenSpellAbility(sa);
        }
        scripted = null;
        Card host = sa.getHostCard();
        try {
            if (sa.isLandAbility()) {
                if (!sa.canPlay()) {
                    lastPlayError = "land can't be played now";
                    return true;
                }
                sa.resolve();
                Card now = getGame().getCardState(host);
                lastPlayError = now != null && now.isInZone(ZoneType.Battlefield) ? null : "land did not reach the battlefield";
                return true;
            }
            boolean played = playWithRollback(sa, null);
            lastPlayError = played ? null : "Forge refused to put it on the stack (illegal targets or unpayable cost)";
        } catch (RuntimeException e) {
            lastPlayError = "exception while playing: " + e;
            throw e;
        }
        return true;
    }

    @Override
    public void declareAttackers(Player attacker, Combat combat) {
        if (auto) {
            super.declareAttackers(attacker, combat);
            return;
        }
        Object answer = session.park(Decision.Kind.ATTACK, player, combat);
        if (answer == AI) {
            super.declareAttackers(attacker, combat);
        }
    }

    @Override
    public void declareBlockers(Player defender, Combat combat) {
        if (auto) {
            super.declareBlockers(defender, combat);
            return;
        }
        Object answer = session.park(Decision.Kind.BLOCK, player, combat);
        if (answer == AI) {
            super.declareBlockers(defender, combat);
        }
    }
}
