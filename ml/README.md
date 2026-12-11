# ml/

Python side of the cube simulator: learned drafter, deckbuilder and (later)
player models, trained on 17Lands data (`mix mtg.seventeen_lands`, files in
`../data/17lands/`) and on Forge simulations (`mix mtg.sim`).

Python 3.12 + PyTorch (MPS on Apple Silicon), managed with uv:

    cd ml
    uv sync                 # create .venv from uv.lock
    uv run python script.py
