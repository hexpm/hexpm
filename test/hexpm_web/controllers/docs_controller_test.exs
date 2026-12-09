defmodule HexpmWeb.DocsControllerTest do
  use HexpmWeb.ConnCase

  test "the public keys page lists the root keys at the address that Hex clients print" do
    for path <- ["/docs/public-keys", "/docs/public_keys"] do
      html = build_conn() |> get(path) |> html_response(200)

      assert public_keys(html) == {
               [
                 "SHA256:LItKI0m9M7l66RE0m7OqI6tbfe2WgDSatLLa0/mKiaw",
                 "SHA256:g/SC5k7tzkr+wOevYZrgQ5H+tGz4ffEYrHWFVtkI/og",
                 "SHA256:wQdXHbOsNW3tykbl/cuIrMe5YDuWMN66zQ+Mdk7bBuI"
               ],
               "8TepzfBmXMNVz+MwATdg5V++BUQHK21O8pFp/UFB2nM"
             }
    end
  end

  test "the public keys page lists the staging keys on staging" do
    Application.put_env(:hexpm, :registry_public_keys, :staging)
    on_exit(fn -> Application.put_env(:hexpm, :registry_public_keys, :prod) end)

    html = build_conn() |> get("/docs/public-keys") |> html_response(200)

    assert public_keys(html) == {
             [
               "SHA256:XzmBWqWGqoj1KiCgm9OtmqdTaGHXX+mN+hFu102RnDM",
               "SHA256:6Bzo4IxjSnMudRETwBWh/7q8Uv6WQtfYdTVN7dapuX8",
               "SHA256:BuiKGhNBhV0l++5cgCseLV2zx81ElkdJS0wO7g1/fiU"
             ],
             "gA4GhjH3SAn3w42bEInIvjtq6Z0RjloDIz2mPwLXtTU"
           }
  end

  test "every in-page link in the dependency policies guide points at a heading on it" do
    document =
      build_conn()
      |> get("/docs/dependency-policies")
      |> html_response(200)
      |> LazyHTML.from_document()

    anchors =
      LazyHTML.query(document, ~s(.docs-content a[href^="#"]))
      |> LazyHTML.attribute("href")
      |> Enum.uniq()

    assert "#checking-the-lockfile" in anchors
    assert "#choosing-an-audit-mode" in anchors

    for "#" <> id <- anchors do
      assert [_heading] = LazyHTML.query(document, ~s([id="#{id}"])) |> Enum.to_list(),
             "no element with id #{id}"
    end
  end

  test "renders the organization SSO setup guide in the docs navigation" do
    enable_sso_docs()

    document =
      build_conn()
      |> get("/docs/organization-sso")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert [link] =
             LazyHTML.query(document, ~s(#docs-nav a[href="/docs/organization-sso"]))
             |> Enum.to_list()

    assert LazyHTML.text(link) =~ "Organization SSO"
    assert LazyHTML.attribute(link, "class") |> List.first() =~ "bg-blue-50"
  end

  test "the organization SSO guide sends custom-domain issuers to support" do
    enable_sso_docs()

    document =
      build_conn()
      |> get("/docs/organization-sso")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert LazyHTML.text(document) =~
             "If your issuer is on a custom domain, contact support@hex.pm before configuring it."

    assert [_link] =
             LazyHTML.query(document, ~s(.docs-content a[href="mailto:support@hex.pm"]))
             |> Enum.to_list()
  end

  test "every in-page link in the organization SSO guide points at a heading on it" do
    enable_sso_docs()

    document =
      build_conn()
      |> get("/docs/organization-sso")
      |> html_response(200)
      |> LazyHTML.from_document()

    anchors =
      LazyHTML.query(document, ~s(.docs-content a[href^="#"]))
      |> LazyHTML.attribute("href")
      |> Enum.uniq()

    assert "#just-in-time-membership" in anchors
    assert "#verified-domains" in anchors

    for "#" <> id <- anchors do
      assert [_heading] = LazyHTML.query(document, ~s([id="#{id}"])) |> Enum.to_list(),
             "no element with id #{id}"
    end
  end

  test "renders the navigation as a sidebar on desktop and a collapsed accordion below it" do
    html =
      build_conn()
      |> get("/docs/rebar3-usage")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    assert [sidebar] = LazyHTML.query(document, "nav#docs-nav") |> Enum.to_list()
    assert LazyHTML.attribute(sidebar, "class") |> List.first() =~ "hidden lg:block"

    assert [accordion] = LazyHTML.query(document, "details#docs-nav-mobile") |> Enum.to_list()
    assert LazyHTML.attribute(accordion, "class") |> List.first() =~ "lg:hidden"
    assert LazyHTML.attribute(accordion, "open") == []
    assert LazyHTML.query(accordion, "summary") |> LazyHTML.text() =~ "Rebar3 usage"

    for nav <- [sidebar, accordion] do
      assert [link] = LazyHTML.query(nav, ~s(a[href="/docs/rebar3-usage"])) |> Enum.to_list()
      assert LazyHTML.attribute(link, "class") |> List.first() =~ "bg-blue-50"
      assert [_] = LazyHTML.query(nav, ~s(a[href="/docs/public-keys"])) |> Enum.to_list()
      assert [tasks] = LazyHTML.query(nav, ~s(a[href="https://hexdocs.pm/hex"])) |> Enum.to_list()
      assert LazyHTML.attribute(tasks, "target") == ["_blank"]
    end
  end

  test "renders the leaked API keys guide in the docs navigation" do
    document =
      build_conn()
      |> get("/docs/leaked-keys")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert [link] =
             LazyHTML.query(document, ~s(#docs-nav a[href="/docs/leaked-keys"]))
             |> Enum.to_list()

    assert LazyHTML.text(link) =~ "Leaked keys"
    assert [class] = LazyHTML.attribute(link, "class")
    assert class =~ "bg-blue-50"
  end

  test "hides the organization SSO guide and navigation when SSO is off" do
    put_feature_flag(:organization_sso, mode: :off)
    assert_sso_docs_hidden()
  end

  test "hides the organization SSO guide and navigation for an empty beta allowlist" do
    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: [])

    assert_sso_docs_hidden()
  end

  test "renders the keys guide in the docs navigation" do
    html =
      build_conn()
      |> get("/docs/keys")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    assert [link] =
             LazyHTML.query(document, ~s(nav#docs-nav a[href="/docs/keys"])) |> Enum.to_list()

    assert LazyHTML.attribute(link, "class") |> List.first() =~ "bg-blue-50"
    assert LazyHTML.query(document, "#personal-keys") |> Enum.count() == 1
    assert LazyHTML.query(document, "#organization-keys") |> Enum.count() == 1
  end

  test "renders the Workload Identity guide in the docs navigation" do
    enable_workload_identity_docs()

    document =
      build_conn()
      |> get("/docs/workload-identity")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert [_] = LazyHTML.query(document, "#organization-workload-identities") |> Enum.to_list()

    assert [_] =
             LazyHTML.query(document, ~s(a[href="/docs/publish#staged-publishing"]))
             |> Enum.to_list()

    assert [link] =
             LazyHTML.query(document, ~s(#docs-nav a[href="/docs/workload-identity"]))
             |> Enum.to_list()

    assert LazyHTML.text(link) =~ "Workload Identity"
    assert [class] = LazyHTML.attribute(link, "class")
    assert class =~ "bg-blue-50"
  end

  test "hides the Workload Identity guide and navigation when the feature is off" do
    put_feature_flag(:workload_identity, mode: :off)

    build_conn()
    |> get("/docs/workload-identity")
    |> response(404)

    html =
      build_conn()
      |> get("/docs/usage")
      |> html_response(200)

    refute html =~ ~s(href="/docs/workload-identity")
  end

  test "shows the Workload Identity guide in beta once a user or organization is listed" do
    put_feature_flag(:workload_identity, mode: :beta, beta_users: [], beta_organizations: [])

    build_conn()
    |> get("/docs/workload-identity")
    |> response(404)

    put_feature_flag(:workload_identity, beta_users: ["someone"])

    build_conn()
    |> get("/docs/workload-identity")
    |> html_response(200)
  end

  test "publish docs link to Workload Identity when the feature is on" do
    enable_workload_identity_docs()

    html =
      build_conn()
      |> get("/docs/publish")
      |> html_response(200)

    assert html =~ ~s(href="/docs/workload-identity")
  end

  test "publish docs link to the staged publishing section" do
    document =
      build_conn()
      |> get("/docs/publish")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert [_] = document |> LazyHTML.query("#staged-publishing") |> Enum.to_list()

    assert [_, _] =
             document |> LazyHTML.query(~s(p a[href="#staged-publishing"])) |> Enum.to_list()
  end

  test "2FA documentation and navigation follow their own rollout availability" do
    put_feature_flag(:organization_sso, mode: :off, beta_organizations: [])

    for {config, visible?} <- [
          {[mode: :off, beta_organizations: ["pilot"]], false},
          {[mode: :beta, beta_organizations: []], false},
          {[mode: :beta, beta_organizations: ["pilot"]], true},
          {[mode: :enabled, beta_organizations: []], true}
        ] do
      put_feature_flag(:organization_tfa, config)
      html = build_conn() |> get("/docs/usage") |> html_response(200)
      assert html =~ ~s(href="/docs/organization-tfa") == visible?
      refute html =~ ~s(href="/docs/organization-sso")

      assert build_conn()
             |> get("/docs/organization-tfa")
             |> response(if visible?, do: 200, else: 404)
    end
  end

  test "usage guide code blocks have a copy control" do
    html =
      build_conn()
      |> get("/docs/usage")
      |> html_response(200)

    document = LazyHTML.from_document(html)

    assert [button | _] =
             LazyHTML.query(document, ~s(.docs-content button[phx-hook="CopyButton"]))
             |> Enum.to_list()

    assert [target_id] = LazyHTML.attribute(button, "data-copy-target")
    assert [target] = LazyHTML.query(document, "##{target_id}") |> Enum.to_list()
    assert [value] = LazyHTML.attribute(target, "data-value")
    assert value =~ "defmodule MyProject.MixProject"
    refute value =~ "```"
  end

  defp assert_sso_docs_hidden do
    build_conn()
    |> get("/docs/organization-sso")
    |> response(404)

    html =
      build_conn()
      |> get("/docs/usage")
      |> html_response(200)

    refute html =~ ~s(href="/docs/organization-sso")
  end

  defp enable_sso_docs do
    put_feature_flag(:organization_sso, mode: :beta, beta_organizations: ["pilot"])
  end

  defp enable_workload_identity_docs do
    put_feature_flag(:workload_identity, mode: :enabled)
  end

  # Returns the printed root key fingerprints after checking each one against
  # the key under it, and the SHA-256 of the DER of the RSA key
  defp public_keys(html) do
    fingerprints =
      Regex.scan(~r/Fingerprint: <code>(SHA256:[^<]+)<\/code>/, html, capture: :all_but_first)
      |> List.flatten()

    {root_pems, [rsa_pem]} =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query(".markdown-code-block")
      |> LazyHTML.attribute("data-value")
      |> Enum.split(-1)

    Application.ensure_all_started(:ssh)
    assert Enum.map(root_pems, &to_string(:hex_repo.fingerprint(&1))) == fingerprints

    [{:SubjectPublicKeyInfo, rsa_der, _}] = :public_key.pem_decode(rsa_pem)
    {fingerprints, Base.encode64(:crypto.hash(:sha256, rsa_der), padding: false)}
  end
end
