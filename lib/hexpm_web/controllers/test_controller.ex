defmodule HexpmWeb.TestController do
  use HexpmWeb, :controller

  import HexpmWeb.RequestHelpers, only: [build_usage_info: 1]

  alias Hexpm.Accounts.{Key, KeyGrantor, KeyPermission, TFAApp, User, Users}
  alias Hexpm.OAuth.{Client, DeviceCode, DeviceCodes, Tokens}
  alias Hexpm.Repo
  import Ecto.Query

  def names(conn, _params) do
    Hexpm.Store.get(:repo_bucket, "names", [])
    |> send_object(conn)
  end

  def versions(conn, _params) do
    Hexpm.Store.get(:repo_bucket, "versions", [])
    |> send_object(conn)
  end

  def package(conn, %{"repository" => repository, "package" => package}) do
    Hexpm.Store.get(:repo_bucket, "repos/#{repository}/packages/#{package}", [])
    |> send_object(conn)
  end

  def package(conn, %{"package" => package}) do
    Hexpm.Store.get(:repo_bucket, "packages/#{package}", [])
    |> send_object(conn)
  end

  def tarball(conn, %{"repository" => repository, "ball" => ball}) do
    Hexpm.Store.get(:repo_bucket, "repos/#{repository}/tarballs/#{ball}", [])
    |> send_object(conn)
  end

  def tarball(conn, %{"ball" => ball}) do
    Hexpm.Store.get(:repo_bucket, "tarballs/#{ball}", [])
    |> send_object(conn)
  end

  def policy(conn, %{"repository" => repository, "name" => name}) do
    Hexpm.Store.get(:repo_bucket, "repos/#{repository}/policies/#{name}", [])
    |> send_object(conn)
  end

  def user(conn, params) do
    params = Map.put(params, "emails", [%{"email" => params["email"]}])

    case Users.add(params, audit: audit_data(conn)) do
      {:ok, user} ->
        put_tfa_secret(user, params["tfa"])
        send_resp(conn, 201, "")

      {:error, changeset} ->
        conn
        |> put_status(400)
        |> render(:error,
          error: %{error: "Failed to create user", details: inspect(changeset.errors)}
        )
    end
  end

  defp put_tfa_secret(user, %{"secret" => secret}) when is_binary(secret) do
    {:ok, app} = TFAApp.build("Authenticator app", secret)

    user
    |> User.add_tfa_app(app)
    |> Repo.update!()
  end

  defp put_tfa_secret(_user, _tfa), do: :ok

  def key(conn, params) do
    if user = Users.get(params["username"], [:emails]) do
      case create_key(user, params, audit: %{audit_data(conn) | user: user}) do
        {:ok, key} ->
          conn
          |> put_status(201)
          |> put_view(HexpmWeb.API.KeyView)
          |> render(:show, key: key, authing_key: nil)

        {:error, changeset} ->
          conn
          |> put_status(400)
          |> render(:error,
            error: %{error: "Failed to create key", details: inspect(changeset.errors)}
          )
      end
    else
      conn
      |> put_status(400)
      |> render(:error, error: %{error: "User not found"})
    end
  end

  # Hex's test suites authenticate with user keys that have repository
  # permissions. hex.pm no longer creates those but accepts the ones that exist,
  # so they're added to the key after its permissions are validated.
  #
  # Hex's test suites create keys that publish for users without 2FA, so the
  # keys are created as if the user had it.
  defp create_key(user, params, opts) do
    {repository_permissions, permissions} =
      params["permissions"]
      |> List.wrap()
      |> Enum.split_with(&(&1["domain"] in ["repository", "repositories"]))

    grantor = %{KeyGrantor.new(user, user, nil) | tfa_enabled: true}

    if repository_permissions == [] do
      case Keys.create(user, params, Keyword.put(opts, :grantor, grantor)) do
        {:ok, %{key: key}} -> {:ok, key}
        {:error, :key, changeset, _} -> {:error, changeset}
      end
    else
      user
      |> Key.build(grantor, %{params | "permissions" => permissions})
      |> put_repository_permissions(repository_permissions, permissions)
      |> Repo.insert()
    end
  end

  defp put_repository_permissions(changeset, repository_permissions, permissions) do
    kept = if permissions == [], do: [], else: Ecto.Changeset.get_change(changeset, :permissions)

    added =
      Enum.map(repository_permissions, fn permission ->
        %KeyPermission{domain: permission["domain"], resource: permission["resource"]}
      end)

    Ecto.Changeset.put_embed(changeset, :permissions, kept ++ added)
  end

  def repo(conn, params) do
    {:ok, organization} =
      Organizations.create(conn.assigns.current_user, params,
        audit: %{
          user: %User{},
          user_agent: "TEST",
          remote_ip: "127.0.0.1",
          request_id: List.first(get_resp_header(conn, "x-request-id")),
          auth_credential: conn.assigns.auth_credential
        }
      )

    organization
    |> Ecto.Changeset.change(%{billing_active: true})
    |> Hexpm.Repo.update!()

    send_resp(conn, 204, "")
  end

  def installs_csv(conn, _params) do
    send_resp(conn, 200, "")
  end

  def oauth_client(conn, params) do
    attrs = %{
      name: params["name"],
      client_id: params["client_id"],
      client_type: params["client_type"] || "public",
      client_secret: params["client_secret"],
      redirect_uris: params["redirect_uris"] || [],
      allowed_grant_types: params["allowed_grant_types"] || Client.valid_grant_types(),
      allowed_scopes: params["allowed_scopes"] || ["api", "api:read", "api:write", "repositories"]
    }

    changeset = Client.changeset(%Client{}, attrs)

    case Repo.insert(changeset, on_conflict: :replace_all, conflict_target: :client_id) do
      {:ok, _client} ->
        send_resp(conn, 201, "")

      {:error, changeset} ->
        conn
        |> put_status(400)
        |> render(:error,
          error: %{error: "Failed to create client", details: inspect(changeset.errors)}
        )
    end
  end

  def organization_tfa(conn, %{"organization" => name}) do
    organization = Organizations.get(name)

    if organization && Organizations.access?(organization, conn.assigns.current_user, "admin") do
      organization |> Ecto.Changeset.change(tfa_required_at: DateTime.utc_now()) |> Repo.update!()
      send_resp(conn, 204, "")
    else
      not_found(conn)
    end
  end

  def oauth_token(conn, params) do
    user = Users.get(params["username"])

    if is_nil(user) do
      conn
      |> put_status(400)
      |> render(:error, error: %{error: "User not found"})
    else
      client_id = params["client_id"] || "78ea6566-89fd-481e-a1d6-7d9d78eacca8"
      scopes = String.split(params["scope"] || "api repositories", " ")
      usage_info = build_usage_info(conn)

      audit_data = %{
        user: user,
        auth_credential: nil,
        user_agent: conn.assigns[:user_agent],
        remote_ip: HexpmWeb.RequestHelpers.parse_ip(conn.remote_ip),
        request_id: List.first(get_resp_header(conn, "x-request-id"))
      }

      case Tokens.create_session_and_token_for_user(
             user,
             client_id,
             scopes,
             "authorization_code",
             "test_grant",
             with_refresh_token: true,
             usage_info: usage_info,
             audit: audit_data
           ) do
        {:ok, token} ->
          render(conn, :oauth_token, token: token)

        {:error, changeset} ->
          conn
          |> put_status(400)
          |> render(:error,
            error: %{error: "Failed to create token", details: inspect(changeset.errors)}
          )
      end
    end
  end

  def oauth_device_authorize(conn, params) do
    user_code = params["user_code"]
    username = params["username"]

    if is_nil(user_code) or is_nil(username) do
      conn
      |> put_status(400)
      |> render(:error, error: %{error: "Missing user_code or username"})
    else
      user = Users.get(username)

      if is_nil(user) do
        conn
        |> put_status(400)
        |> render(:error, error: %{error: "User not found"})
      else
        device_code = DeviceCodes.get_by_user_code(user_code)

        if is_nil(device_code) do
          conn
          |> put_status(400)
          |> render(:error, error: %{error: "Device code not found"})
        else
          case DeviceCodes.authorize_device(user_code, user, device_code.scopes) do
            {:ok, _device_code} ->
              render(conn, :oauth_device_authorize, response: %{status: "authorized"})

            {:error, reason, description} ->
              conn
              |> put_status(400)
              |> render(:error, error: %{error: Atom.to_string(reason), description: description})
          end
        end
      end
    end
  end

  def oauth_device_pending(conn, _params) do
    device_code =
      from(d in DeviceCode,
        where: d.status == "pending",
        order_by: [desc: d.inserted_at],
        limit: 1
      )
      |> Repo.one()

    if device_code do
      response = %{
        user_code: device_code.user_code,
        device_code: device_code.device_code,
        status: device_code.status
      }

      render(conn, :oauth_device_pending, response: response)
    else
      conn
      |> put_status(404)
      |> render(:error, error: %{error: "No pending device codes"})
    end
  end

  def raise_error(_conn, _params) do
    raise "test error"
  end

  def exit_process(_conn, _params) do
    exit(:test_exit)
  end

  def throw_value(_conn, _params) do
    throw(:test_throw)
  end

  defp send_object(nil, conn), do: send_resp(conn, 404, "")
  defp send_object(obj, conn), do: send_resp(conn, 200, obj)
end
