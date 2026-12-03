defmodule HexpmWeb.Templates.Dashboard.Security.Components.AuthenticatorAppCard do
  @moduledoc """
  Authenticator app management card component.
  Lists the user's authenticator apps and allows adding and removing them.
  """
  use Phoenix.Component
  use PhoenixHTMLHelpers
  import HexpmWeb.Components.Buttons
  import HexpmWeb.Components.Form, only: [sudo_form: 1]
  import HexpmWeb.Components.Modal, only: [show_modal: 1]
  import HexpmWeb.Components.ConfirmationModal
  import HexpmWeb.Components.Table
  import HexpmWeb.Components.Tooltip
  import HexpmWeb.ViewHelpers, only: [pretty_date: 2]
  import HexpmWeb.ViewIcons, only: [icon: 3]
  alias Hexpm.Accounts.TFA
  use Hexpm.Shared

  use Phoenix.VerifiedRoutes,
    endpoint: HexpmWeb.Endpoint,
    router: HexpmWeb.Router,
    statics: HexpmWeb.static_paths()

  attr :user, :map, required: true

  def authenticator_app_card(assigns) do
    assigns =
      assigns
      |> assign(:apps, assigns.user.tfa.apps)
      |> assign(:max_apps, TFA.max_apps())

    ~H"""
    <div class="bg-white dark:bg-grey-800 border border-grey-200 dark:border-grey-700 rounded-lg p-8">
      <h2 class="text-grey-900 dark:text-white text-xl font-semibold mb-4">
        Authenticator Apps
      </h2>

      <p class="text-grey-600 dark:text-grey-300 text-sm mb-6">
        A code from any of these apps can be used for two-factor authentication.
        You can add up to {@max_apps} apps.
      </p>

      <.table>
        <:header>
          <th class="px-0 py-3 text-left text-xs font-semibold text-grey-500 dark:text-grey-300 uppercase tracking-wider">
            Name
          </th>
          <th class="px-4 py-3 text-left text-xs font-semibold text-grey-500 dark:text-grey-300 uppercase tracking-wider">
            Added
          </th>
          <th class="px-4 py-3 text-right text-xs font-semibold text-grey-500 dark:text-grey-300 uppercase tracking-wider">
            Actions
          </th>
        </:header>
        <:row :for={app <- @apps}>
          <.app_row app={app} removable={length(@apps) > 1} />
        </:row>
      </.table>

      <%!-- Modals rendered outside the table to avoid invalid HTML inside <tbody> --%>
      <%= if length(@apps) > 1 do %>
        <.confirmation_modal
          :for={app <- @apps}
          id={"remove-tfa-app-#{app.id}"}
          current_user={@user}
          title="Remove Authenticator App?"
          message={"Codes from \"#{app.name}\" will no longer be accepted for two-factor authentication."}
          confirm_text="Remove App"
          confirm_action={~p"/dashboard/security/remove-tfa-app/#{app.id}"}
          danger={true}
        />
      <% end %>

      <.sudo_form
        :if={length(@apps) < @max_apps}
        current_user={@user}
        action={~p"/dashboard/security/enable-tfa"}
        id="add-tfa-app-form"
      >
        <.button type="submit" variant="outline" size="md" class="border-dashed">
          <span class="flex items-center gap-1">
            {icon(:heroicon, "plus", width: 14, height: 14)}
            <span>Add Authenticator App</span>
          </span>
        </.button>
      </.sudo_form>
    </div>
    """
  end

  attr :app, :map, required: true
  attr :removable, :boolean, required: true

  defp app_row(assigns) do
    ~H"""
    <tr>
      <td class="px-0 py-4">
        <span class="text-base font-medium text-grey-800 dark:text-white break-words">
          {@app.name}
        </span>
      </td>

      <td class="px-4 py-4 whitespace-nowrap">
        <span :if={@app.inserted_at} class="text-sm text-grey-600 dark:text-grey-300">
          {pretty_date(@app.inserted_at, :short)}
        </span>
      </td>

      <td class="px-4 py-4">
        <div class="flex items-center justify-end gap-1">
          <%= if @removable do %>
            <.tooltip text="Remove authenticator app">
              <.icon_button
                icon="trash"
                variant="danger"
                phx-click={show_modal("remove-tfa-app-#{@app.id}")}
                aria-label="Remove authenticator app"
              />
            </.tooltip>
          <% else %>
            <.tooltip text="Your only authenticator app can't be removed">
              <.icon_button icon="trash" variant="default" disabled />
            </.tooltip>
          <% end %>
        </div>
      </td>
    </tr>
    """
  end
end
