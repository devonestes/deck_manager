# Doppelgang

A Magic: The Gathering rules engine built up from first principles, one card
at a time. It knows five cards so far: Forest, Island, Mountain, Lightning Bolt and
Counterspell.

At every point the engine says whose decision it is and lists every legal
option; whatever picks an option is a player. Players are plugins
(`Doppelgang.Agent`): `Random` picks any legal option, `Rules` is a hand-written
agent for the Bolt and Counterspell decks.

    mix test                                          # the everyday tests
    mix test.all                                      # with the slow ones: training, whole drafts; run before a merge
    mix doppelgang.train vintage --bootstrap          # find a cube's decks and give each its own networks
    mix doppelgang.improve vintage --hours 3          # improve its worst deck, then the next worst, and so on
    mix doppelgang.decks                              # what every deck of every cube has of its own
    mix doppelgang.play --games 100                   # random vs random, Bolts and Counterspells
    mix doppelgang.play --deck "Forest:60"            # pick the deck both players use
    mix doppelgang.play --games 1 --log               # with the event log
    mix doppelgang.match rules random --games 1000    # one agent against another
    mix doppelgang.match rules:play_or_draw=play rules  # an agent option, A/B tested

See `lib/doppelgang.ex` for the API and what the rules cover.

This project stands alone: it doesn't depend on the deck_manager app in the
parent folder.
