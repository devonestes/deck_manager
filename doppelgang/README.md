# Doppelgang

A Magic: The Gathering rules engine built up from first principles, one card
at a time. It knows five cards so far: Forest, Island, Mountain, Lightning Bolt and
Counterspell.

At every point the engine says whose decision it is and lists every legal
option; whatever picks an option is a player. Players are plugins
(`Doppelgang.Agent`); the only one so far picks at random.

    mix test
    mix doppelgang.play --games 100                   # random vs random, Bolts and Counterspells
    mix doppelgang.play --deck "Forest:60"            # pick the deck both players use
    mix doppelgang.play --games 1 --log               # with the event log

See `lib/doppelgang.ex` for the API and what the rules cover.

This project stands alone: it doesn't depend on the deck_manager app in the
parent folder.
