defmodule HexpmWeb.Components.VersionAdoptionTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias HexpmWeb.Components.VersionAdoption

  test "puts release labels right of their line near the start of the chart" do
    days = Enum.map(0..89, &Date.add(~D[2026-01-01], &1))

    groups = [
      group("2.0.x", %{version: "2.0.0", index: 80}),
      group("1.0.x", %{version: "1.0.0-rc.10", index: 1})
    ]

    chart = %{days: days, groups: groups}

    labels =
      render_component(&VersionAdoption.version_adoption/1,
        adoption: %{minor: chart, version: chart}
      )
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(
        "#version-adoption-minor text[text-anchor=start], #version-adoption-minor text[text-anchor=end]"
      )
      |> Enum.map(
        &{String.trim(LazyHTML.text(&1)), &1 |> LazyHTML.attribute("text-anchor") |> hd()}
      )

    assert {"2.0.0", "end"} in labels
    assert {"1.0.0-rc.10", "start"} in labels
  end

  defp group(label, released) do
    %{
      label: label,
      other?: false,
      week_share: 0.5,
      shares: List.duplicate(0.5, 90),
      released: released
    }
  end

  test "shows – on the days before a version was published" do
    days = Enum.map(0..89, &Date.add(~D[2026-01-01], &1))
    shares = List.duplicate(0.0, 80) ++ List.duplicate(0.5, 10)

    chart = %{
      days: days,
      groups: [
        %{
          label: "2.0.0",
          other?: false,
          week_share: 0.5,
          shares: shares,
          released: %{version: "2.0.0", index: 80}
        },
        %{
          label: "1.0.0",
          other?: false,
          week_share: 0.5,
          shares: Enum.map(shares, &(1 - &1)),
          released: nil
        }
      ]
    }

    [data] =
      render_component(&VersionAdoption.version_adoption/1,
        adoption: %{minor: chart, version: chart}
      )
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#version-adoption-minor [data-adoption-chart]")
      |> LazyHTML.attribute("data-adoption-chart")

    [newest, older] = Jason.decode!(data)["groups"]
    assert Enum.at(newest["shares"], 79) == "–"
    assert Enum.at(newest["shares"], 80) == "50%"
    assert Enum.at(older["shares"], 0) == "100%"
  end
end
