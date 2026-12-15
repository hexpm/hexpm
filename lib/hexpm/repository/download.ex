defmodule Hexpm.Repository.Download do
  use Hexpm.Schema

  @derive {HexpmWeb.Stale, last_modified: nil}

  schema "downloads" do
    belongs_to :package, Package
    belongs_to :release, Release
    field :downloads, :integer
    field :day, :date
  end

  defmacrop date_trunc(period, expr) when is_binary(period) do
    query = "date_trunc('#{period}', ?)"

    quote do
      fragment(unquote(query), unquote(expr))
    end
  end

  defmacrop date_trunc_format(period, format, expr)
            when is_binary(period) and is_binary(format) do
    query = "to_char(date_trunc('#{period}', ?), '#{format}')"

    quote do
      fragment(unquote(query), unquote(expr))
    end
  end

  def query_filter(query, filter) do
    case filter do
      :day ->
        from(
          d in query,
          group_by: d.day,
          order_by: d.day,
          select: %Download{
            day: date_trunc_format("day", "YYYY-MM-DD", d.day),
            downloads: sum(d.downloads)
          }
        )

      :month ->
        from(
          d in query,
          group_by: date_trunc("month", d.day),
          order_by: date_trunc("month", d.day),
          select: %Download{
            day: date_trunc_format("month", "YYYY-MM", d.day),
            downloads: sum(d.downloads)
          }
        )
    end
  end

  def before_date(query, date) do
    from(d in query, where: d.day <= ^date)
  end

  def since_date(query, date) do
    from(d in query, where: d.day >= ^date)
  end

  def last_day() do
    from(d in Download, select: max(d.day))
  end

  def by_period(package_id, filter) do
    from(d in Download, where: d.package_id == ^package_id)
    |> Download.query_filter(filter)
  end

  def by_packages_period(package_ids, filter) do
    from(d in Download, where: d.package_id in ^package_ids)
    |> Download.query_filter_with_package(filter)
  end

  def by_release_groups(
        package_id,
        release_ids,
        minor_groups,
        version_groups,
        first_day,
        last_day
      ) do
    from(d in Download,
      join:
        g in fragment(
          "SELECT * FROM unnest(?::integer[], ?::integer[], ?::integer[]) AS g(release_id, minor, version)",
          ^release_ids,
          ^minor_groups,
          ^version_groups
        ),
      on: g.release_id == d.release_id,
      where: d.package_id == ^package_id and d.day >= ^first_day and d.day <= ^last_day,
      group_by: [d.day, g.minor, g.version],
      select: {d.day, g.minor, g.version, sum(d.downloads)}
    )
  end

  def query_filter_with_package(query, :day) do
    from(
      d in query,
      group_by: [d.package_id, d.day],
      order_by: d.day,
      select: %Download{
        package_id: d.package_id,
        day: date_trunc_format("day", "YYYY-MM-DD", d.day),
        downloads: sum(d.downloads)
      }
    )
  end
end
