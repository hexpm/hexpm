defmodule HexpmWeb.DocsControllerTest do
  use HexpmWeb.ConnCase

  @root_keys [
    """
    -----BEGIN PUBLIC KEY-----
    MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEnlCjUIrDO5cr8pFCWnWKpCRZisCheOTn
    t62BsIIsE5TOoP9jcwJ1wmGOEaXN28gbhamkBoItm0APbxkRbcdgTxZdtbFkvOAF
    /vq9dmxjPja7cz64AVjQn0dXuObgIMLi
    -----END PUBLIC KEY-----
    """,
    """
    -----BEGIN PUBLIC KEY-----
    MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE4dKUMP5hteBmf4XrZi8ELqDiLkO38ww5
    UOPoig+LvpHBXnDgVG7fOMWmgP7FFJaV7dOxCYdEGrVRhZYybVpZCfhUzpfIcJPs
    cZ1e9DG67fltCDpSzUU1PPx5+5bI9cf3
    -----END PUBLIC KEY-----
    """,
    """
    -----BEGIN PUBLIC KEY-----
    MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE+J4+nS1KQoGW2+Y7/ZaHpqbKPAfHZNp2
    FXg7GTEzrvGgP7eo0NM9MEv5yxD2IsAPw9Rtz+URpS2GZcXMg6ETIr01MfZkTX4j
    CbRfoN0A1dYcYoroPyj4rIi/PV2+2HxW
    -----END PUBLIC KEY-----
    """
  ]

  test "links to package pages from the publishing guides and the Hex navigation" do
    for path <- ["/docs/publish", "/docs/rebar3-publish"] do
      guide = build_conn() |> get(path) |> html_response(200) |> LazyHTML.from_document()

      assert [_] =
               LazyHTML.query(guide, ~s(.docs-content a[href="/docs/package-pages"]))
               |> Enum.to_list()
    end

    document =
      build_conn()
      |> get("/docs/package-pages")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert [link] =
             LazyHTML.query(document, ~s(#docs-nav a[href="/docs/package-pages"]))
             |> Enum.to_list()

    assert LazyHTML.attribute(link, "class") |> List.first() =~ "bg-blue-50"
    assert [_] = LazyHTML.query(document, "#relative-links-and-images") |> Enum.to_list()
  end

  test "the public keys page lists the configured keys with the fingerprints that Hex clients print" do
    Application.put_env(:hexpm, :registry_root_keys, Enum.map(@root_keys, &String.trim/1))
    on_exit(fn -> Application.put_env(:hexpm, :registry_root_keys, []) end)

    for path <- ["/docs/public-keys", "/docs/public_keys"] do
      html = build_conn() |> get(path) |> html_response(200)

      assert public_keys(html) == {
               Enum.zip(
                 [
                   "SHA256:LItKI0m9M7l66RE0m7OqI6tbfe2WgDSatLLa0/mKiaw",
                   "SHA256:g/SC5k7tzkr+wOevYZrgQ5H+tGz4ffEYrHWFVtkI/og",
                   "SHA256:wQdXHbOsNW3tykbl/cuIrMe5YDuWMN66zQ+Mdk7bBuI"
                 ],
                 Enum.map(@root_keys, &String.trim/1)
               ),
               String.trim(Application.fetch_env!(:hexpm, :public_key))
             }
    end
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

  # Returns the printed root key fingerprints, each paired with the key under
  # it, and the RSA key
  defp public_keys(html) do
    fingerprints =
      Regex.scan(~r/Fingerprint: <code>(SHA256:[^<]+)<\/code>/, html, capture: :all_but_first)
      |> List.flatten()

    {root_pems, [rsa_pem]} =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query(".markdown-code-block")
      |> LazyHTML.attribute("data-value")
      |> Enum.map(&String.trim/1)
      |> Enum.split(-1)

    {Enum.zip(fingerprints, root_pems), rsa_pem}
  end
end
