defmodule HexpmWeb.DocsView do
  use HexpmWeb, :view
  alias HexpmWeb.DocsView

  defp docs_sections() do
    [
      {"Mix",
       [
         %{view: :usage, label: "Usage", href: ~p"/docs/usage"},
         %{view: :publish, label: "Publishing packages", href: ~p"/docs/publish"},
         %{view: :private, label: "Private packages", href: ~p"/docs/private"},
         %{
           view: :dependency_policies,
           label: "Dependency policies",
           href: ~p"/docs/dependency-policies"
         },
         %{external: true, label: "Tasks", href: "https://hexdocs.pm/hex"}
       ]},
      {"Rebar",
       [
         %{view: :rebar3_usage, label: "Usage", href: ~p"/docs/rebar3-usage"},
         %{view: :rebar3_publish, label: "Publishing packages", href: ~p"/docs/rebar3-publish"},
         %{view: :rebar3_private, label: "Private packages", href: ~p"/docs/rebar3-private"},
         %{
           external: true,
           label: "Tasks",
           href: "https://rebar3.org/docs/package_management/hex_package_management/"
         }
       ]},
      {"Gleam",
       [
         %{view: :gleam_usage, label: "Usage", href: ~p"/docs/gleam-usage"},
         %{external: true, label: "Tasks", href: "https://gleam.run/command-line-reference/"}
       ]},
      {"Hex",
       [
         %{view: :package_pages, label: "Package pages", href: ~p"/docs/package-pages"},
         %{view: :keys, label: "Keys", href: ~p"/docs/keys"}
       ] ++
         organization_sso_link() ++
         organization_tfa_link() ++
         workload_identity_link() ++
         [
           %{view: :faq, label: "FAQ", href: ~p"/docs/faq"},
           %{view: :self_hosting, label: "Self-hosting", href: ~p"/docs/self-hosting"},
           %{view: :mirrors, label: "Mirrors", href: ~p"/docs/mirrors"},
           %{view: :public_keys, label: "Public keys", href: ~p"/docs/public-keys"},
           %{view: :leaked_keys, label: "Leaked keys", href: ~p"/docs/leaked-keys"}
         ]}
    ]
  end

  defp organization_tfa_link() do
    if Hexpm.Accounts.OrganizationTFA.available?(),
      do: [
        %{view: :organization_tfa, label: "Organization 2FA", href: ~p"/docs/organization-tfa"}
      ],
      else: []
  end

  defp organization_sso_link() do
    if Hexpm.Accounts.SSO.available?(),
      do: [
        %{view: :organization_sso, label: "Organization SSO", href: ~p"/docs/organization-sso"}
      ],
      else: []
  end

  defp workload_identity_link() do
    if Hexpm.WorkloadIdentities.available?(),
      do: [
        %{
          view: :workload_identity,
          label: "Workload Identity",
          href: ~p"/docs/workload-identity"
        }
      ],
      else: []
  end

  defp docs_link_class(true),
    do:
      "block px-3 py-1.5 text-sm rounded transition-colors bg-blue-50 dark:bg-blue-900/30 text-blue-600 dark:text-blue-200 font-medium"

  defp docs_link_class(false),
    do:
      "block px-3 py-1.5 text-sm rounded transition-colors text-grey-700 dark:text-grey-200 hover:bg-grey-50 dark:hover:bg-grey-700"

  defp public_keys_page(assigns) do
    DocsView
    |> render_to_string("public_keys.md", assigns)
    |> HexpmWeb.MarkdownEngine.render_docs()
  end

  defp root_key_fingerprint(pem), do: pem |> :hex_repo.fingerprint() |> List.to_string()
end
