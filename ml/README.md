# ml/

Python side of the cube simulator: a learned drafter and deckbuilder (and,
later, player), trained to imitate strong 17Lands players. Cards are described
by their features (cost, colors, types, stats, keywords, rules text), never by
name, so the models can judge cube cards they've never seen.

Python 3.12 + PyTorch (MPS on Apple Silicon), managed with uv:

    cd ml
    uv sync                 # create .venv from uv.lock

## Data

    mix mtg.seventeen_lands --list                    # what 17Lands publishes
    mix mtg.seventeen_lands BLB DSK --kinds draft,game # into data/17lands/
    uv run python prep_drafts.py                      # strong players' picks -> processed/picks.*.npz
    uv run python prep_decks.py                       # strong players' decks -> processed/decks.*.npz

"Strong" = game win rate of at least 58% over at least 50 games.

## Models (saved to data/models/)

    uv run python pick_model.py                       # pick model, every prepped set
    uv run python pick_model.py --holdout BLB DSK     # transfer test on unseen sets
    uv run python deck_model.py                       # deck model (starts from pick_model.pt)
    uv run python deck_model.py --holdout BLB DSK --init-cards <pick model that held them out>

## Evaluation

    uv run python eval_picks.py --model M             # agreement by pack x pick-in-pack
    uv run python diagnose_picks.py --model M         # color vs card-choice disagreements
    uv run python deck_baseline.py BLB DSK FDN        # the Elixir heuristic deckbuilder, same scoring
    uv run python curve_check.py --pick P --deck D --baseline 500   # mana curves vs strong players
    uv run python rank_cube.py pauper_cube            # first-pick ranking of a cube

## Where things stand (December 2026, 25 sets)

| | Sets it trained on | Unseen sets (BLB, DSK) |
|---|---|---|
| Pick agreement with strong players | ~70% | ~52% (human pick in top 3: 85-89%) |
| Deck: maindeck cards off | ~3 | ~4.7 (heuristic builder: 6.3-7.9) |
| Deck: same main colors | 89-95% | 87-91% (heuristic: 80-85%) |

On unseen sets, most pick disagreements are between two on-color cards
(card power), not color. Mana curves match strong players closely except
DSK drafting, where the model takes slightly more expensive cards.
