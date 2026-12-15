defmodule HexpmWeb.PackageView do
  use HexpmWeb, :view

  import HexpmWeb.Components.Badge
  import HexpmWeb.Components.PackageLayout
  import HexpmWeb.Components.VersionAdoption

  def show_sort_info(nil), do: show_sort_info(:name)
  def show_sort_info(:name), do: "Sort: Name"
  def show_sort_info(:inserted_at), do: "Sort: Recently created"
  def show_sort_info(:updated_at), do: "Sort: Recently updated"
  def show_sort_info(:total_downloads), do: "Sort: Total downloads"
  def show_sort_info(:recent_downloads), do: "Sort: Recent downloads"
  def show_sort_info(_param), do: nil

  def downloads_for_package(package, downloads) do
    Map.get(downloads, package.id, %{"all" => 0, "recent" => 0})
  end

  def display_downloads(package_downloads, :recent_downloads),
    do: Map.get(package_downloads, "recent")

  def display_downloads(package_downloads, _view), do: Map.get(package_downloads, "all")

  def display_downloads_for_opposite_views(package_downloads, :recent_downloads) do
    downloads = display_downloads(package_downloads, :all) || 0
    "total downloads: #{ViewHelpers.human_number_space(downloads)}"
  end

  def display_downloads_for_opposite_views(package_downloads, _view) do
    downloads = display_downloads(package_downloads, :recent_downloads) || 0
    "recent downloads: #{ViewHelpers.human_number_space(downloads)}"
  end

  def display_downloads_view_title(:recent_downloads), do: "recent downloads"
  def display_downloads_view_title(_view), do: "total downloads"

  def dep_snippet(:mix, %{name: name, repository: repo}, release) do
    version = snippet_version(:mix, release.version)
    app_name = (release.meta && release.meta.app) || name
    organization = snippet_organization(repo.name)
    do_dep_snippet(:mix, {name, app_name}, version, organization)
  end

  def dep_snippet(:rebar, %{name: name}, release) do
    version = snippet_version(:rebar, release.version)
    app_name = (release.meta && release.meta.app) || name
    do_dep_snippet(:rebar, {name, app_name}, version)
  end

  def dep_snippet(:erlang_mk, package, release) do
    version = snippet_version(:erlang_mk, release.version)
    "dep_#{package.name} = hex #{version}"
  end

  def dep_snippet(:gleam, package, release) do
    "gleam add #{package.name}@#{release.version}"
  end

  defp do_dep_snippet(tool, name, version, organization \\ nil)

  defp do_dep_snippet(:mix, {name, app_name}, version, organization) when name == app_name,
    do: "{:#{name}, \"#{version}\"#{organization}}"

  defp do_dep_snippet(:mix, {name, app_name}, version, organization),
    do: "{#{app_name(:mix, app_name)}, \"#{version}\", hex: :#{name}#{organization}}"

  defp do_dep_snippet(:rebar, {name, app_name}, version, _organization) when name == app_name do
    "{#{name}, \"#{version}\"}"
  end

  defp do_dep_snippet(:rebar, {name, app_name}, version, _organization) do
    "{#{app_name(:rebar, app_name)}, \"#{version}\", {pkg, #{name}}}"
  end

  def snippet_version(:mix, %Version{major: 0, minor: minor, patch: patch, pre: []}) do
    "~> 0.#{minor}.#{patch}"
  end

  def snippet_version(:mix, %Version{major: major, minor: minor, pre: []}) do
    "~> #{major}.#{minor}"
  end

  def snippet_version(:mix, %Version{major: major, minor: minor, patch: patch, pre: pre}) do
    "~> #{major}.#{minor}.#{patch}#{pre_snippet(pre)}"
  end

  def snippet_version(other, %Version{major: major, minor: minor, patch: patch, pre: pre})
      when other in [:rebar, :erlang_mk] do
    "#{major}.#{minor}.#{patch}#{pre_snippet(pre)}"
  end

  def snippet_organization("hexpm"), do: ""
  def snippet_organization(repository), do: ", organization: #{inspect(repository)}"

  defp pre_snippet([]) do
    ""
  end

  defp pre_snippet(pre) do
    "-" <>
      Enum.map_join(pre, ".", fn
        int when is_integer(int) -> Integer.to_string(int)
        string when is_binary(string) -> string
      end)
  end

  @elixir_atom_chars ~r"^[a-zA-Z_][a-zA-Z_0-9]*$"
  @erlang_atom_chars ~r"^[a-z][a-zA-Z_0-9]*$"

  defp app_name(:mix, name) do
    if Regex.match?(@elixir_atom_chars, name) do
      ":#{name}"
    else
      ":#{inspect(name)}"
    end
  end

  defp app_name(:rebar, name) do
    if Regex.match?(@erlang_atom_chars, name) do
      name
    else
      "'#{name}'"
    end
  end

  def retirement_message(%{reason: reason, message: message}) do
    reason_text = ReleaseRetirement.reason_text(reason)
    retirement_head(:message, reason) ++ retirement_body(:message, reason_text, message)
  end

  def retirement_html(%{reason: reason, message: message}) do
    reason_text = ReleaseRetirement.reason_text(reason)
    retirement_head(:html, reason) ++ retirement_body(:html, reason_text, message)
  end

  defp retirement_head(:message, _reason), do: ["Retired package"]
  defp retirement_head(:html, _reason), do: [content_tag(:strong, "Retired package:")]

  defp retirement_body(:message, nil, nil), do: []
  defp retirement_body(:message, reason_text, nil), do: [": ", reason_text]
  defp retirement_body(:message, nil, message), do: [": ", message]
  defp retirement_body(:message, reason, message), do: [": ", reason, " - ", message]
  defp retirement_body(:html, nil, nil), do: []
  defp retirement_body(:html, reason_text, nil), do: [" ", reason_text]
  defp retirement_body(:html, nil, message), do: [" ", message]
  defp retirement_body(:html, reason, message), do: [" ", reason, " - ", message]

  def path_for_audit_logs(package, options \\ %{})

  def path_for_audit_logs(%{repository: %{id: 1}} = package, options) do
    ~p"/packages/#{package}/audit-logs?#{options}"
  end

  def path_for_audit_logs(package, options) do
    ~p"/packages/#{package.repository}/#{package}/audit-logs?#{options}"
  end

  def path_for_versions(package, options \\ %{})

  def path_for_versions(%{repository: %{id: 1}} = package, options) do
    ~p"/packages/#{package}/versions?#{options}"
  end

  def path_for_versions(package, options) do
    ~p"/packages/#{package.repository}/#{package}/versions?#{options}"
  end

  def path_for_dependents(package, options \\ %{})

  def path_for_dependents(%{repository: %{id: 1}} = package, options) do
    ~p"/packages/#{package}/dependents?#{options}"
  end

  def path_for_dependents(package, options) do
    ~p"/packages/#{package.repository}/#{package}/dependents?#{options}"
  end

  @doc """
  This function turns an audit_log struct into a short description.

  Please check Hexpm.Accounts.AuditLog.extract_params/2 to see all the
  package related actions and their params structures.
  """

  def humanize_audit_log_info(%{action: action, params: params}) do
    case action do
      "docs.publish" ->
        do_docs_action("Publish documentation", version_from_params(params))

      "docs.revert" ->
        do_docs_action("Revert documentation", version_from_params(params))

      "owner.add" ->
        do_owner_action(:add, params)

      "owner.update" ->
        do_owner_action(:update, params)

      "owner.transfer" ->
        do_owner_action(:transfer, params)

      "owner.remove" ->
        do_owner_action(:remove, params)

      "package.staged_publishing.configure" ->
        if params["require_staged_publishing"],
          do: "Require staged publishing",
          else: "Disable staged publishing"

      "release.publish" ->
        do_release_action("Publish release", version_from_params(params))

      "release.revert" ->
        do_release_action("Revert release", version_from_params(params))

      "release.retire" ->
        do_release_action("Retire release", version_from_params(params))

      "release.unretire" ->
        do_release_action("Unretire release", version_from_params(params))

      "workload_identity.create" ->
        do_workload_identity_action("Add workload identity", params)

      "workload_identity.update" ->
        do_workload_identity_action("Change workload identity", params)

      "workload_identity.remove" ->
        do_workload_identity_action("Remove workload identity", params)

      _ ->
        "Action not recognized"
    end
  end

  defp do_docs_action(base_message, nil), do: base_message

  defp do_docs_action(base_message, release_version),
    do: "#{base_message} for release #{release_version}"

  defp do_owner_action(:add, %{"user" => %{"username" => username}, "level" => level})
       when not is_nil(username) and not is_nil(level),
       do: "Add #{username} as a level #{level} owner"

  defp do_owner_action(:add, _params), do: "Add owner"

  defp do_owner_action(:update, %{"user" => %{"username" => username}, "level" => level})
       when not is_nil(username) and not is_nil(level),
       do: "Update #{username} role to #{level}"

  defp do_owner_action(:update, _params), do: "Update owner role"

  defp do_owner_action(:transfer, %{"user" => %{"username" => username}})
       when not is_nil(username),
       do: "Transfer owner to #{username}"

  defp do_owner_action(:transfer, _params), do: "Transfer owner"

  defp do_owner_action(:remove, %{"user" => %{"username" => username}, "level" => level})
       when not is_nil(username) and not is_nil(level),
       do: "Remove level #{level} owner #{username}"

  defp do_owner_action(:remove, _params), do: "Remove owner"

  defp do_release_action(base_message, nil), do: base_message

  defp do_release_action(base_message, release_version),
    do: "#{base_message} #{release_version}"

  defp version_from_params(params) when is_map(params), do: params["release"]["version"]

  defp do_workload_identity_action(base_message, %{"workflow" => workflow} = params)
       when is_binary(workflow) do
    case HexpmWeb.ViewHelpers.audited_workload_identity_repositories(params) do
      nil -> base_message
      repositories -> "#{base_message} #{repositories} (#{workflow})"
    end
  end

  defp do_workload_identity_action(base_message, _params), do: base_message

  def affected_requirements_for(advisory, package) do
    advisory.affected_versions
    |> Enum.filter(&(&1.package_id == package.id))
    |> Enum.map(& &1.requirement)
  end

  def cvss_severity(%Hexpm.Security.Advisory{
        cvss_vector: vector,
        cvss_score: score,
        cvss_rating: rating
      })
      when is_binary(vector) and is_number(score) and is_binary(rating) do
    %{score: score, rating: rating, vector: vector}
  end

  def cvss_severity(_), do: nil

  def severity_badge_variant("critical"), do: "red"
  def severity_badge_variant("high"), do: "red"
  def severity_badge_variant("medium"), do: "yellow"
  def severity_badge_variant("low"), do: "blue"
  def severity_badge_variant(_), do: "default"

  def cvss_calculator_url(vector) do
    "https://www.first.org/cvss/calculator/#{cvss_version(vector)}##{vector}"
  end

  defp cvss_version(<<"CVSS:4.0/", _::binary>>), do: "4.0"
  defp cvss_version(<<"CVSS:3.1/", _::binary>>), do: "3.1"
  defp cvss_version(<<"CVSS:3.0/", _::binary>>), do: "3.0"
  defp cvss_version(_), do: "3.1"

  def doc_content(%{release: nil} = assigns) do
    ~H"""
    <div :if={@description} class="text-grey-600 dark:text-grey-300 mb-8 leading-relaxed">
      {description_html(@description)}
    </div>
    """
  end

  # The iframe reports a missing readme itself.
  def doc_content(%{doc_kind: :readme} = assigns) do
    ~H"""
    <.doc_frame package={@package} release={@release} doc_kind={:readme}>
      <:fallback>{description_html(@description)}</:fallback>
    </.doc_frame>
    """
  end

  def doc_content(%{doc_kind: kind, doc_kinds: kinds} = assigns) when is_map_key(kinds, kind) do
    ~H"""
    <.doc_frame package={@package} release={@release} doc_kind={@doc_kind}>
      <:fallback>{unpublished_text(@doc_kind)}</:fallback>
    </.doc_frame>
    """
  end

  def doc_content(assigns) do
    ~H"""
    <p class="text-grey-600 dark:text-grey-300 leading-relaxed">
      {unpublished_text(@doc_kind)}
    </p>
    """
  end

  def share_percent(_downloads, 0), do: percent(0)
  def share_percent(downloads, total), do: percent(downloads / total)

  def share_width(_downloads, 0), do: 0
  def share_width(downloads, total), do: Float.round(downloads / total * 100, 1)

  defp description_html(nil), do: nil

  defp description_html(description) do
    description |> ViewHelpers.text_length(300) |> text_to_html(insert_brs: false)
  end

  defp unpublished_text(doc_kind) do
    "This package does not publish a #{Hexpm.Docs.Files.label(doc_kind)} file."
  end

  # assets/js/app.js finds these elements by id.
  defp doc_frame(assigns) do
    ~H"""
    <div
      id="readme-loading"
      class="flex items-center justify-center py-12 text-grey-400 dark:text-grey-300"
    >
      <svg class="animate-spin h-6 w-6 mr-3" viewBox="0 0 24 24" fill="none">
        <circle
          class="opacity-25"
          cx="12"
          cy="12"
          r="10"
          stroke="currentColor"
          stroke-width="4"
        >
        </circle>
        <path
          class="opacity-75"
          fill="currentColor"
          d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z"
        >
        </path>
      </svg>
      Loading {doc_frame_title(@doc_kind)}...
    </div>

    <div
      id="readme-fallback"
      class="text-grey-600 dark:text-grey-300 mb-8 leading-relaxed hidden"
    >
      {render_slot(@fallback)}
    </div>

    <iframe
      id="readme-frame"
      src={ViewHelpers.readme_url(@package, @release.version, @doc_kind)}
      sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
      loading="lazy"
      referrerpolicy="no-referrer"
      title={"#{doc_frame_title(@doc_kind)} for #{ViewHelpers.package_name(@package)}"}
      class="w-full border-0 opacity-0 h-0 overflow-hidden"
    ></iframe>
    """
  end

  defp doc_frame_title(:readme), do: "README"
  defp doc_frame_title(kind), do: Hexpm.Docs.Files.label(kind)
end
