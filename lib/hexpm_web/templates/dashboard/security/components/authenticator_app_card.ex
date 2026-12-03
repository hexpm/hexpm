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
  import HexpmWeb.ViewHelpers, only: [pretty_date: 1]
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

      <p class="text-grey-600 dark:text-grey-300 text-sm mb-4">
        A code from any of these apps can be used for two-factor authentication.
        You can add up to {@max_apps} apps.
      </p>

      <ul class="divide-y divide-grey-200 dark:divide-grey-700 border border-grey-200 dark:border-grey-700 rounded-lg mb-4">
        <li :for={app <- @apps} class="flex items-center justify-between gap-4 p-4">
          <div class="min-w-0">
            <p class="text-grey-900 dark:text-white font-medium truncate">{app.name}</p>
            <p :if={app.inserted_at} class="text-grey-500 dark:text-grey-300 text-sm">
              Added {pretty_date(app.inserted_at)}
            </p>
          </div>
          <.button
            :if={length(@apps) > 1}
            type="button"
            variant="danger"
            phx-click={show_modal("remove-tfa-app-#{app.id}")}
          >
            Remove
          </.button>
        </li>
      </ul>

      <.sudo_form
        :if={length(@apps) < @max_apps}
        current_user={@user}
        action={~p"/dashboard/security/enable-tfa"}
        id="add-tfa-app-form"
      >
        <.button type="submit" variant="outline">
          Add Authenticator App
        </.button>
      </.sudo_form>
    </div>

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
    """
  end
end
