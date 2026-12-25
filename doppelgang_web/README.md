# Doppelgang table

Draft the pauper cube against seven Doppelgang bots, build a deck, and play one of them,
in the browser. Runs on this laptop and needs no network once set up.

    cd doppelgang_web
    mix deps.get                  # once
    mix doppelgang_web.images     # once: card images from Scryfall (~46 MB, git-ignored)
    ELIXIR_ERL_OPTIONS="+MIscs 8192" mix run --no-halt   # room for all cubes' networks (`Doppelgang.Roomy`); then open http://localhost:4040

- **Draft**: click a card to take it; the other seats are the draft bots (`Doppelgang.Draft`).
- **Build**: starts from the deck builder's suggestion; click cards between deck and
  sideboard, set basic lands, then pick which bot from your pod to play.
- **Play**: cards you can use are outlined; click one, or a move in the list on the right.
  Priority is passed for you when you could only pass or make mana, and outside your main
  phases, blocks, and the bot's attacks and end step, unless something is on the stack.
  "Pay mana for me" lets the bot's rules choose which lands pay your costs.
- The bot is the rule-based agent with its checks, and knows your decklist (as in the
  bot-against-bot games); it never sees your hand.
- Your draft, deck and game survive a page reload, not a server restart.
- Quick game: constructed decks from `Doppelgang.Decks`, no draft.

## Data from your games

- **Flags.** "Flag a bot move…" in the game's side panel saves a move of the bot's you
  think was poor, with your note, in `flags/`. `mix doppelgang_web.flags` shows what the bot
  did then and what it does now in each flagged position.
- **Games.** Every game you start is recorded in `games/` (git-ignored) as training data
  for the bot's value model: run `mix doppelgang.value --model mlp --table-games
  ../doppelgang_web/games` in `doppelgang/` to train on them with the bots' own games.

