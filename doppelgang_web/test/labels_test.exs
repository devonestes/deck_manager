defmodule DoppelgangWeb.LabelsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Object, State}
  alias DoppelgangWeb.Labels

  defp put(s, p, name, attrs \\ []) do
    object =
      struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  test "attacking a planeswalker and the legend rule have words" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, second] = Enum.sort(s.order)
    {walker, s} = put(s, second, "Vraska, Golgari Queen", counters: %{loyalty: 4})
    {bear, s} = put(s, first, "Grizzly Bears")
    d = %Doppelgang.Decision{player: first, kind: :attack, options: [{:attack, bear, walker}]}

    assert {"Attack Vraska, Golgari Queen with Grizzly Bears", ^bear} =
             Labels.option({:attack, bear, walker}, d, s)

    legend = %Doppelgang.Decision{player: second, kind: :legend_rule, context: %{permanents: []}}
    assert Labels.prompt(legend, s) =~ "legend rule"
  end
end
