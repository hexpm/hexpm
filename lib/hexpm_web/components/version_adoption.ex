defmodule HexpmWeb.Components.VersionAdoption do
  use Phoenix.Component

  # Width a release label is measured against when deciding where it goes. The
  # labels are hidden on narrow screens, where the plot is smaller than this.
  @plot_px 700

  # Newest version first. A band is a tint of its color with a line in the full
  # color along its lower edge, like the downloads chart in the package sidebar.
  @colors [
    %{
      fill: "fill-[#7c3aed]/20 dark:fill-[#9370f3]/35",
      line: "stroke-[#7c3aed] dark:stroke-[#9370f3]",
      swatch: "bg-[#7c3aed] dark:bg-[#9370f3]"
    },
    %{
      fill: "fill-[#00b894]/20 dark:fill-[#00a888]/35",
      line: "stroke-[#00b894] dark:stroke-[#00a888]",
      swatch: "bg-[#00b894] dark:bg-[#00a888]"
    },
    %{
      fill: "fill-[#f47230]/20 dark:fill-[#e76624]/35",
      line: "stroke-[#f47230] dark:stroke-[#e76624]",
      swatch: "bg-[#f47230] dark:bg-[#e76624]"
    },
    %{
      fill: "fill-[#257de0]/20 dark:fill-[#338ced]/35",
      line: "stroke-[#257de0] dark:stroke-[#338ced]",
      swatch: "bg-[#257de0] dark:bg-[#338ced]"
    },
    %{
      fill: "fill-[#ee7fac]/20 dark:fill-[#e24d8b]/35",
      line: "stroke-[#ee7fac] dark:stroke-[#e24d8b]",
      swatch: "bg-[#ee7fac] dark:bg-[#e24d8b]"
    }
  ]
  @other_color %{
    fill: "fill-grey-300/30 dark:fill-grey-500/35",
    line: "stroke-grey-300 dark:stroke-grey-500",
    swatch: "bg-grey-300 dark:bg-grey-500"
  }

  attr :adoption, :map, required: true

  def version_adoption(assigns) do
    ~H"""
    <div
      id="version-adoption"
      class="group/adoption mb-4 bg-white dark:bg-grey-800 border border-grey-200 dark:border-grey-700 rounded-lg"
    >
      <div class="flex flex-wrap items-center justify-between gap-3 px-5 py-4 border-b border-grey-200 dark:border-grey-700">
        <h2 class="text-grey-900 dark:text-grey-100 text-xl font-semibold">Version adoption</h2>
        <div
          role="radiogroup"
          aria-label="Group versions by"
          class="inline-flex rounded-md border border-grey-200 dark:border-grey-700 bg-grey-50 dark:bg-grey-900 p-0.5"
        >
          <.grouping_option grouping="minor" checked>Minor versions</.grouping_option>
          <.grouping_option grouping="version">All versions</.grouping_option>
        </div>
      </div>
      <div
        id="version-adoption-minor"
        class="group-has-[.version-adoption-version:checked]/adoption:hidden"
      >
        <.adoption_chart chart={@adoption.minor} label="Share of daily downloads by minor version" />
      </div>
      <div
        id="version-adoption-version"
        class="hidden group-has-[.version-adoption-version:checked]/adoption:block"
      >
        <.adoption_chart chart={@adoption.version} label="Share of daily downloads by version" />
      </div>
    </div>
    """
  end

  attr :grouping, :string, required: true
  attr :checked, :boolean, default: false
  slot :inner_block, required: true

  defp grouping_option(assigns) do
    ~H"""
    <label class="inline-flex items-center px-2 py-0.5 rounded cursor-pointer whitespace-nowrap text-xs font-medium text-grey-500 dark:text-grey-300 hover:text-grey-900 dark:hover:text-white has-[:checked]:bg-white dark:has-[:checked]:bg-grey-700 has-[:checked]:text-grey-900 dark:has-[:checked]:text-white has-[:checked]:shadow-sm has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-primary-500">
      <input
        type="radio"
        name="version-adoption"
        value={@grouping}
        checked={@checked}
        class={["sr-only", "version-adoption-#{@grouping}"]}
      />
      {render_slot(@inner_block)}
    </label>
    """
  end

  attr :chart, :map, required: true
  attr :label, :string, required: true

  # The plot is drawn in a stretched SVG, one unit per day across and 100 units
  # down. Its text is drawn in a second SVG on top in CSS pixels, so it keeps
  # its size whatever the width of the plot.
  defp adoption_chart(assigns) do
    %{days: days, groups: groups} = assigns.chart
    count = length(days)

    groups =
      groups
      |> Enum.with_index()
      |> Enum.map(fn {group, index} ->
        Map.merge(group, %{index: index, color: color(group, index)})
      end)

    assigns =
      assign(assigns,
        plot_width: max(count - 1, 1),
        groups: groups,
        bands: bands(groups, count),
        x_labels: x_labels(days, count),
        markers: markers(groups, count),
        data: hover_data(days, groups)
      )

    ~H"""
    <div class="flex items-baseline justify-between px-5 pt-4 text-xs text-grey-500 dark:text-grey-300">
      <span>Share of daily downloads</span>
      <span>Last 90 days</span>
    </div>
    <div class="relative mt-7 mb-7 ml-14 mr-5 h-44 sm:h-56" data-adoption-chart={@data}>
      <div data-adoption-plot class="absolute inset-0 overflow-hidden rounded-md">
        <svg
          viewBox={"0 0 #{@plot_width} 100"}
          preserveAspectRatio="none"
          class="block h-full w-full select-none"
          aria-hidden="true"
        >
          <line
            :for={y <- [25, 50, 75]}
            x1="0"
            x2={@plot_width}
            y1={y}
            y2={y}
            stroke-width="1"
            vector-effect="non-scaling-stroke"
            class="stroke-grey-100 dark:stroke-grey-700"
          />
          <g :for={band <- @bands} data-band={band.index} class="transition-opacity duration-150">
            <path d={band.fill} class={band.color.fill} />
            <path
              :if={band.line}
              d={band.line}
              fill="none"
              stroke-width="1.75"
              stroke-linejoin="round"
              stroke-linecap="round"
              vector-effect="non-scaling-stroke"
              class={band.color.line}
            />
          </g>
        </svg>
      </div>
      <svg
        class="pointer-events-none absolute inset-0 h-full w-full overflow-visible"
        role="img"
        aria-label={@label}
      >
        <text
          :for={{label, y} <- [{"100%", "0%"}, {"50%", "50%"}, {"0%", "100%"}]}
          x="-8"
          y={y}
          dy="0.35em"
          text-anchor="end"
          font-size="11"
          font-family="ui-monospace, SFMono-Regular, monospace"
          fill="#9ca3af"
        >
          {label}
        </text>
        <text
          :for={{label, x, anchor, class} <- @x_labels}
          x={x}
          y="100%"
          dy="18"
          text-anchor={anchor}
          font-size="11"
          font-family="ui-monospace, SFMono-Regular, monospace"
          fill="#9ca3af"
          class={class}
        >
          {label}
        </text>
        <g :for={marker <- @markers}>
          <line
            x1={marker.x}
            x2={marker.x}
            y1="-6"
            y2="100%"
            stroke-width="1"
            stroke-dasharray="2 3"
            class="stroke-grey-400 dark:stroke-grey-300"
          />
          <text
            :if={marker.label}
            x={marker.x}
            dx={marker.dx}
            y="-10"
            text-anchor={marker.anchor}
            font-size="11"
            font-family="ui-monospace, SFMono-Regular, monospace"
            class="fill-grey-500 dark:fill-grey-300 max-sm:hidden"
          >
            {marker.label}
          </text>
        </g>
        <line
          data-adoption-crosshair
          x1="0"
          x2="0"
          y1="0"
          y2="100%"
          stroke-width="1"
          visibility="hidden"
          class="stroke-grey-900/40 dark:stroke-grey-100/50"
        />
      </svg>
      <div
        data-adoption-tooltip
        class="pointer-events-none absolute top-2 z-10 hidden min-w-40 rounded-lg bg-grey-900 px-3 py-2 text-xs text-white shadow-lg dark:bg-grey-100 dark:text-grey-900"
      >
      </div>
    </div>
    <div class="flex flex-wrap items-center gap-x-4 gap-y-1.5 px-5 pb-4 text-xs text-grey-900 dark:text-grey-100">
      <span
        :for={group <- @groups}
        data-adoption-legend={group.index}
        class="inline-flex cursor-default items-center gap-1.5"
      >
        <span class={["inline-block size-2.5 rounded-sm", group.color.swatch]}></span>
        <span class="font-mono">{group.label}</span>
        <span class="text-grey-500 dark:text-grey-300 tabular-nums">{percent(group.week_share)}</span>
      </span>
      <span class="ml-auto text-grey-500 dark:text-grey-300">% of last 7 days</span>
    </div>
    """
  end

  defp color(%{other?: true}, _index), do: @other_color
  defp color(_group, index), do: Enum.at(@colors, index)

  defp percent_x(index, count), do: "#{Float.round(index / max(count - 1, 1) * 100, 3)}%"

  # Stacked bottom to top: "Other", then the oldest version to the newest. The
  # line along a band's lower edge starts the day before its first downloads.
  defp bands(groups, count) do
    {bands, _base} =
      groups
      |> Enum.reverse()
      |> Enum.map_reduce(List.duplicate(0.0, count), fn group, base ->
        top = Enum.zip_with(base, group.shares, &(&1 + &2))
        upper = curve(coordinates(top))
        lower = curve(coordinates(base))
        first = Enum.find_index(group.shares, &(&1 > 0)) || count

        band = %{
          index: group.index,
          color: group.color,
          fill: "M#{path(upper)}L#{reverse_path(lower)}Z",
          line:
            if Enum.any?(base, &(&1 > 0)) and first < count do
              "M#{path(Enum.drop(lower, max(first - 1, 0)))}"
            end
        }

        {band, top}
      end)

    bands
  end

  defp coordinates(shares) do
    shares
    |> Enum.with_index()
    |> Enum.map(fn {share, i} -> {i / 1, (1 - min(share, 1.0)) * 100} end)
  end

  # Monotone cubic segments, so a curve never overshoots the days it joins
  # and the bands stay inside 0% to 100%.
  defp curve([_]), do: []

  defp curve(points) do
    tangents = tangents(points)

    points
    |> Enum.zip(tangents)
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [{{x1, y1}, t1}, {{x2, y2}, t2}] ->
      third = (x2 - x1) / 3
      {{x1, y1}, {x1 + third, y1 + t1 * third}, {x2 - third, y2 - t2 * third}, {x2, y2}}
    end)
  end

  defp tangents(points) do
    slopes =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [{x1, y1}, {x2, y2}] -> (y2 - y1) / (x2 - x1) end)

    inner =
      slopes
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [s0, s1] ->
        if s0 * s1 <= 0,
          do: 0.0,
          else: sign(s0) * min(min(abs(s0), abs(s1)), abs(s0 + s1) / 4) * 2
      end)

    [hd(slopes)] ++ inner ++ [List.last(slopes)]
  end

  defp sign(x) when x < 0, do: -1
  defp sign(_x), do: 1

  defp path([{start, _, _, _} | _] = segments) do
    coordinate(start) <>
      Enum.map_join(segments, fn {_, c1, c2, finish} ->
        "C#{coordinate(c1)} #{coordinate(c2)} #{coordinate(finish)}"
      end)
  end

  defp reverse_path(segments) do
    segments
    |> Enum.reverse()
    |> Enum.map(fn {start, c1, c2, finish} -> {finish, c2, c1, start} end)
    |> path()
  end

  defp coordinate({x, y}), do: "#{Float.round(x / 1, 2)},#{Float.round(y / 1, 2)}"

  defp hover_data(days, groups) do
    Jason.encode!(%{
      days: Enum.map(days, &Calendar.strftime(&1, "%b %-d, %Y")),
      groups:
        Enum.map(groups, fn group ->
          %{
            label: group.label,
            swatch: group.color.swatch,
            shares: hover_shares(group)
          }
        end)
    })
  end

  # A version shows "–" on the days before it was published.
  defp hover_shares(group) do
    released = if group.released, do: group.released.index, else: 0

    group.shares
    |> Enum.with_index()
    |> Enum.map(fn {share, i} ->
      if i < released and share == 0, do: "–", else: percent(share)
    end)
  end

  # A date every two weeks, and every four weeks on narrow screens.
  defp x_labels(days, count) do
    days
    |> Enum.with_index()
    |> Enum.take_every(14)
    |> Enum.with_index()
    |> Enum.map(fn {{day, i}, n} ->
      {Calendar.strftime(day, "%b %-d"), percent_x(i, count),
       if(i == 0, do: "start", else: "middle"), if(rem(n, 2) == 1, do: "max-sm:hidden")}
    end)
  end

  # Labels sit left of their line, or right of it near the start of the plot,
  # and are dropped where they would overlap the next newer one.
  defp markers(groups, count) do
    groups
    |> Enum.filter(& &1.released)
    |> Enum.sort_by(& &1.released.index, :desc)
    |> Enum.map_reduce(:infinity, fn group, next_label_start ->
      index = group.released.index
      px = index / max(count - 1, 1) * @plot_px
      label = group.released.version
      width = String.length(label) * 7

      {anchor, dx, start} =
        if px - 4 - width < 0,
          do: {"start", "4", px + 4},
          else: {"end", "-4", px - 4 - width}

      marker = %{x: percent_x(index, count), label: nil, dx: dx, anchor: anchor}

      if next_label_start == :infinity or start + width + 8 < next_label_start do
        {%{marker | label: label}, start}
      else
        {marker, next_label_start}
      end
    end)
    |> elem(0)
  end

  def percent(share) when share == 0, do: "0%"
  def percent(share) when share < 0.005, do: "<1%"
  def percent(share), do: "#{round(share * 100)}%"
end
