defmodule HexpmWeb.Router do
  use HexpmWeb, :router
  import Phoenix.LiveDashboard.Router
  import HexpmWeb.ControllerHelpers, only: [requires_login: 2, requires_mod: 2]
  alias Hexpm.Accounts.{Organization, User}

  @accepted_formats ~w(json elixir erlang)

  pipeline :accepts_json do
    plug :accepts, ["json"]
    plug HexpmWeb.Plugs.Attack
    plug HexpmWeb.Plugs.ReadOnly
  end

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_flash
    plug :put_root_layout, {HexpmWeb.LayoutView, :root}
    plug :put_layout, {HexpmWeb.LayoutView, :app}

    plug :put_secure_browser_headers
    plug :user_agent, required: false
    plug HexpmWeb.Plugs.Attack

    plug HexpmWeb.Plugs.ContentSecurityPolicy,
      nonces_for: [:script_src, :style_src],
      directives: %{
        # Fallback for directives that don't have explicit rules
        default_src: ~w('self'),
        # 'strict-dynamic' allows scripts loaded by nonced scripts to execute
        script_src: ~w('strict-dynamic'),
        # Gravatar for user/org profile pictures, Stripe tracking pixel
        img_src: ~w('self' data: https://www.gravatar.com https://q.stripe.com),
        # Allow fonts from self and Google Fonts
        font_src: ~w('self' https://fonts.gstatic.com),
        # hcaptcha iframe, asciinema iframe for blog embeds, Stripe Checkout + 3DS
        frame_src:
          ~w('self' https://hcaptcha.com https://*.hcaptcha.com https://asciinema.org https://*.stripe.com),
        # hcaptcha verification, Stripe API (Plausible added at runtime)
        connect_src: ~w('self' https://*.hcaptcha.com https://api.stripe.com),
        # Disallow plugins (Flash, etc.)
        object_src: ~w('none'),
        # Disallow <base> tag hijacking
        base_uri: ~w('self'),
        # Only allow forms to submit to self
        form_action: ~w('self'),
        # Disallow embedding this site in frames (clickjacking protection)
        frame_ancestors: ~w('none')
      }

    plug HexpmWeb.Plugs.ReadOnly,
      allowed_routes: [{"POST", "/logout"}, {"POST", "/impersonation/stop"}],
      write_routes: [
        {"GET", "/auth/:provider/callback"},
        {"GET", "/email/verify"}
      ]

    plug :protect_from_forgery
    plug :login
    plug HexpmWeb.Plugs.Impersonation
    plug :disable_deactivated
    plug :default_repository
  end

  pipeline :upload do
    plug :accepts, @accepted_formats
    plug HexpmWeb.Plugs.ReadOnly
    plug :user_agent
    plug :authenticate
    plug :disable_deactivated
    plug HexpmWeb.Plugs.Attack
    plug :default_repository
  end

  pipeline :api do
    plug :accepts, @accepted_formats

    plug HexpmWeb.Plugs.ReadOnly

    plug :user_agent
    plug :authenticate
    plug :disable_deactivated
    plug HexpmWeb.Plugs.Attack
    plug Corsica, origins: "*", allow_methods: ["HEAD", "GET"]
    plug :default_repository
  end

  # The OAuth endpoints authenticate the client and the grant from the request
  # body, so a refused credential in the Authorization header, which a client
  # renewing it may still send, doesn't refuse the request.
  pipeline :oauth do
    plug :accepts, @accepted_formats

    plug HexpmWeb.Plugs.ReadOnly

    plug :user_agent
    plug :optional_authenticate
    plug HexpmWeb.Plugs.Attack
    plug Corsica, origins: "*", allow_methods: ["HEAD", "GET"]
  end

  pipeline :varsel do
    plug :accepts, ["json"]
    plug :user_agent
    plug HexpmWeb.Plugs.Attack

    # A contact lookup records the disclosure, and VarselAuth records the token
    # id, so it writes even though it is a GET.
    plug HexpmWeb.Plugs.ReadOnly, write_routes: [{"GET", "/api/users/:name/contact"}]
    plug HexpmWeb.Plugs.VarselAuth
  end

  pipeline :browser_api do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :put_secure_browser_headers
    plug :user_agent, required: false
    plug HexpmWeb.Plugs.Attack
    plug HexpmWeb.Plugs.ReadOnly
    plug :protect_from_forgery
    plug :login
    plug HexpmWeb.Plugs.Impersonation
    plug :disable_deactivated
    plug :default_repository
  end

  pipeline :readme do
    plug :accepts, ["html"]
    plug :put_secure_browser_headers
    plug HexpmWeb.Plugs.ReadmeContentSecurityPolicy
    plug HexpmWeb.Plugs.Attack
  end

  # The provisioning agent's surface, authenticated by the connection's SCIM
  # bearer token alone. Not the :api pipeline: its :authenticate would read
  # the token as an OAuth JWT and refuse before the SCIM auth ran.
  pipeline :scim do
    plug :accepts, ["scim", "json"]
    plug :user_agent, required: false

    # Authentication before the throttle, so the throttle keys on the
    # connection. The address is the provider's shared egress, one bucket for
    # every organization provisioned from the same provider cell, and a request
    # that fails authentication costs one hash and one indexed read.
    plug HexpmWeb.Plugs.SCIMAuth
    plug HexpmWeb.Plugs.Attack

    # Both listing routes materialize the rows a member has no handle for yet,
    # so they write even though they are GETs.
    plug HexpmWeb.Plugs.ReadOnly,
      write_routes: [
        {"GET", "/scim/v2/Users"},
        {"GET", "/scim/v2/Users/:id"}
      ]
  end

  pipeline :admin do
    plug :requires_login
    plug :requires_mod
  end

  if Mix.env() == :dev do
    forward "/dev/mailbox", Plug.Swoosh.MailboxPreview
  end

  scope "/", HexpmWeb, host: "preview." do
    get "/", PreviewRedirectController, :index
    get "/sitemap.xml", PreviewRedirectController, :sitemap
    get "/preview/:package/sitemap.xml", PreviewRedirectController, :package_sitemap
    get "/preview/:package/:version/sitemap.xml", PreviewRedirectController, :package_sitemap
    get "/*path", PreviewRedirectController, :path
  end

  scope "/", HexpmWeb, host: "diff." do
    get "/", DiffRedirectController, :index
    get "/diff/:package/:versions", DiffRedirectController, :show
    get "/diffs", DiffRedirectController, :index
    get "/*path", DiffRedirectController, :path
  end

  scope "/", HexpmWeb, host: "readme." do
    pipe_through :readme

    get "/:repository/:name/:version", ReadmeController, :show
    get "/:name/:version", ReadmeController, :show
    get "/:name", ReadmeController, :show
    match :*, "/*path", ReadmeController, :not_found
  end

  scope "/", HexpmWeb do
    get "/preview_sitemap.xml", PreviewRedirectController, :sitemap
    get "/preview/sitemap.xml", SitemapController, :preview_index
    get "/preview/:package/sitemap.xml", SitemapController, :preview_package
  end

  scope "/", HexpmWeb do
    pipe_through :browser

    get "/", PageController, :index
    get "/about", PageController, :about
    get "/pricing", PageController, :pricing
    get "/sponsors", PageController, :sponsors

    get "/login", LoginController, :show
    post "/login", LoginController, :create
    post "/logout", LoginController, :delete
    post "/impersonation/stop", ImpersonationController, :stop

    get "/organizations/:organization/authenticate", OrganizationAuthController, :authenticate

    get "/tfa", TFAAuthController, :show
    post "/tfa", TFAAuthController, :create

    get "/tfa/recovery", TFARecoveryController, :show
    post "/tfa/recovery", TFARecoveryController, :create

    get "/signup", SignupController, :show
    post "/signup", SignupController, :create

    get "/password/new", PasswordController, :show
    post "/password/new", PasswordController, :update

    get "/password/reset", PasswordResetController, :show
    post "/password/reset", PasswordResetController, :create

    get "/email/verify", EmailVerificationController, :verify
    get "/email/verification", EmailVerificationController, :show
    post "/email/verification", EmailVerificationController, :create

    get "/auth/complete-signup", AuthController, :show_username_form
    post "/auth/complete-signup", AuthController, :complete_signup
    get "/auth/:provider", AuthController, :request
    get "/auth/:provider/callback", AuthController, :callback

    get "/sso/callback/:organization", SSOController, :callback, log: false
    get "/sso/link", SSOController, :link, log: false
    post "/sso/link", SSOController, :confirm_link, log: false
    post "/sso/link/cancel", SSOController, :cancel_link, log: false
    get "/sso/org/:organization", SSOController, :start, log: false
    # The code rides in the query string, not the path: both loggers on the
    # endpoint record `conn.request_path`, so a code in the path would be
    # written to stdout and to Sentry on every visit.
    get "/organizations/authorize", SSOController, :authorize, log: false
    post "/organizations/authorize", SSOController, :authorize_organization, log: false

    get "/invites", OrganizationInvitationController, :show, log: false
    post "/invites", OrganizationInvitationController, :accept, log: false

    get "/organization-recovery", OrganizationRecoveryController, :show, log: false
    post "/organization-recovery", OrganizationRecoveryController, :verify, log: false

    get "/sudo", SudoController, :show
    post "/sudo", SudoController, :create
    get "/sudo/github", SudoController, :github
    get "/sudo/recovery", SudoController, :show_recovery
    post "/sudo/recovery", SudoController, :verify_recovery

    get "/oauth/authorize", OAuthController, :authorize
    post "/oauth/authorize", OAuthController, :consent
    get "/oauth/device", DeviceController, :show
    post "/oauth/device", DeviceController, :create
    get "/oauth/device/authorize", DeviceController, :authorize_show
    post "/oauth/device/authorize", DeviceController, :authorize_create

    get "/dashboard/staged-releases", StagedReleaseController, :index

    scope "/dashboard/staged-releases/:repository/:name/:version",
      assigns: %{staged_kind: "release"} do
      get "/", StagedReleaseController, :show
      post "/approve", StagedReleaseController, :approve
      post "/reject", StagedReleaseController, :reject
      get "/release.tar", StagedReleaseController, :tarball
      get "/docs.tar.gz", StagedReleaseController, :docs
    end

    scope "/dashboard/staged-releases/:repository/:name/:version/docs",
      assigns: %{staged_kind: "docs"} do
      get "/", StagedReleaseController, :show
      post "/approve", StagedReleaseController, :approve
      post "/reject", StagedReleaseController, :reject
      get "/docs.tar.gz", StagedReleaseController, :docs
    end

    get "/dashboard/orgs/:dashboard_org/staged-publishing", StagedPublishingController, :show

    post "/dashboard/orgs/:dashboard_org/staged-publishing/enable",
         StagedPublishingController,
         :enable

    post "/dashboard/orgs/:dashboard_org/staged-publishing/disable",
         StagedPublishingController,
         :disable

    get "/dashboard", DashboardController, :index

    get "/users/:username", UserController, :show
    get "/users/:username/stats", UserController, :stats

    get "/orgs/:username", UserController, :show
    get "/orgs/:username/members", UserController, :members

    get "/docs", DocsController, :index
    get "/docs/usage", DocsController, :usage
    get "/docs/publish", DocsController, :publish
    get "/docs/tasks", DocsController, :tasks
    get "/docs/gleam-usage", DocsController, :gleam_usage
    get "/docs/rebar3-usage", DocsController, :rebar3_usage
    get "/docs/rebar3-publish", DocsController, :rebar3_publish
    get "/docs/rebar3-private", DocsController, :rebar3_private
    get "/docs/rebar3-tasks", DocsController, :rebar3_tasks
    get "/docs/private", DocsController, :private
    get "/docs/package-pages", DocsController, :package_pages
    get "/docs/dependency-policies", DocsController, :dependency_policies
    get "/docs/keys", DocsController, :keys
    get "/docs/organization-sso", DocsController, :organization_sso
    get "/docs/workload-identity", DocsController, :workload_identity
    get "/docs/organization-tfa", DocsController, :organization_tfa
    get "/docs/faq", DocsController, :faq
    get "/docs/mirrors", DocsController, :mirrors
    get "/docs/public-keys", DocsController, :public_keys
    # The address in the signature errors of Hex clients
    get "/docs/public_keys", DocsController, :public_keys
    get "/docs/leaked-keys", DocsController, :leaked_keys
    get "/docs/self-hosting", DocsController, :self_hosting

    get "/policies/codeofconduct", PolicyController, :coc
    get "/policies/privacy", PolicyController, :privacy
    get "/policies/termsofservice", PolicyController, :tos
    get "/policies/copyright", PolicyController, :copyright
    get "/policies/package-transfer", PolicyController, :package_transfer
    get "/policies/account-recovery", PolicyController, :account_recovery
    get "/policies/subprocessors", PolicyController, :subprocessors
    get "/policies/dpa", PolicyController, :dpa
    get "/policies/security", PolicyController, :security
    get "/policies/abuse", PolicyController, :abuse

    live_session :packages,
      on_mount: [{HexpmWeb.Live.InitAssigns, :default}, HexpmWeb.Live.StaticReload],
      session: {HexpmWeb.Live.InitAssigns, :session, []} do
      live "/packages", PackageLive.Index, :index
      live "/packages/:name/report", PackageReportLive, :new
      live "/packages/:repository/:name/report", PackageReportLive, :new
      live "/diff/:package/:versions", DiffLive, :show
      live "/diff/:repository/:package/:versions", DiffLive, :show
    end

    get "/diffs", DiffController, :index

    get "/preview/:package", PreviewRedirectController, :latest
    get "/preview/:package/show/*filename", PreviewRedirectController, :latest_file
    get "/preview/:package/:version", PreviewRedirectController, :version
    get "/preview/:package/:version/show/*filename", PreviewRedirectController, :version_file

    live_session :preview,
      on_mount: [{HexpmWeb.Live.InitAssigns, :default}, HexpmWeb.Live.StaticReload] do
      live "/packages/:package/:version/files", PreviewLive, :files
      live "/packages/:package/:version/files/*filename", PreviewLive, :files
      live "/packages/:repository/:package/:version/files", PreviewLive, :files
      live "/packages/:repository/:package/:version/files/*filename", PreviewLive, :files
    end

    get "/packages/:name/owners", PackageOwnerController, :index
    post "/packages/:name/owners", PackageOwnerController, :create
    put "/packages/:name/owners/:username", PackageOwnerController, :update
    delete "/packages/:name/owners/:username", PackageOwnerController, :delete
    get "/packages/:name/staged-publishing", PackageStagedPublishingController, :show
    post "/packages/:name/staged-publishing/enable", PackageStagedPublishingController, :enable

    post "/packages/:name/staged-publishing/disable", PackageStagedPublishingController, :disable
    get "/packages/:name/workload-identities", PackageWorkloadIdentityController, :index
    post "/packages/:name/workload-identities", PackageWorkloadIdentityController, :create

    get "/packages/:name/workload-identities/:id/edit",
        PackageWorkloadIdentityController,
        :edit

    put "/packages/:name/workload-identities/:id", PackageWorkloadIdentityController, :update
    delete "/packages/:name/workload-identities/:id", PackageWorkloadIdentityController, :delete
    get "/packages/:name", PackageController, :show
    get "/packages/:name/audit-logs", PackageController, :audit_logs
    get "/packages/:name/dependents", PackageController, :dependents
    get "/packages/:name/dependencies", PackageController, :dependencies
    get "/packages/:name/versions", PackageController, :versions
    get "/packages/:name/advisories", PackageController, :advisories
    get "/packages/:name/:version/dependencies", PackageController, :dependencies
    get "/packages/:name/:version/advisories", PackageController, :advisories
    get "/packages/:name/versions/retire", ReleaseRetirementController, :show_all
    post "/packages/:name/versions/retire", ReleaseRetirementController, :create_all
    get "/packages/:name/:version/retire", ReleaseRetirementController, :show
    post "/packages/:name/:version/retire", ReleaseRetirementController, :create
    delete "/packages/:name/:version/retire", ReleaseRetirementController, :delete

    # Before `:show`, whose `/packages/:repository/:name/:version` would match these.
    for kind <- Hexpm.Docs.Files.kinds(), kind != :readme do
      get "/packages/:name/:version/#{kind}", PackageController, :docs_file,
        assigns: %{doc_kind: kind}

      get "/packages/:repository/:name/:version/#{kind}", PackageController, :docs_file,
        assigns: %{doc_kind: kind}
    end

    get "/packages/:name/:version", PackageController, :show
    get "/packages/:repository/:name/owners", PackageOwnerController, :index
    post "/packages/:repository/:name/owners", PackageOwnerController, :create
    put "/packages/:repository/:name/owners/:username", PackageOwnerController, :update
    delete "/packages/:repository/:name/owners/:username", PackageOwnerController, :delete
    get "/packages/:repository/:name/staged-publishing", PackageStagedPublishingController, :show

    post "/packages/:repository/:name/staged-publishing/enable",
         PackageStagedPublishingController,
         :enable

    post "/packages/:repository/:name/staged-publishing/disable",
         PackageStagedPublishingController,
         :disable

    get "/packages/:repository/:name/workload-identities",
        PackageWorkloadIdentityController,
        :index

    post "/packages/:repository/:name/workload-identities",
         PackageWorkloadIdentityController,
         :create

    get "/packages/:repository/:name/workload-identities/:id/edit",
        PackageWorkloadIdentityController,
        :edit

    put "/packages/:repository/:name/workload-identities/:id",
        PackageWorkloadIdentityController,
        :update

    delete "/packages/:repository/:name/workload-identities/:id",
           PackageWorkloadIdentityController,
           :delete

    get "/packages/:repository/:name/audit-logs", PackageController, :audit_logs
    get "/packages/:repository/:name/dependents", PackageController, :dependents
    get "/packages/:repository/:name/versions", PackageController, :versions
    get "/packages/:repository/:name/:version/dependencies", PackageController, :dependencies
    get "/packages/:repository/:name/:version/advisories", PackageController, :advisories
    get "/packages/:repository/:name/versions/retire", ReleaseRetirementController, :show_all
    post "/packages/:repository/:name/versions/retire", ReleaseRetirementController, :create_all
    get "/packages/:repository/:name/:version/retire", ReleaseRetirementController, :show
    post "/packages/:repository/:name/:version/retire", ReleaseRetirementController, :create
    delete "/packages/:repository/:name/:version/retire", ReleaseRetirementController, :delete
    get "/packages/:repository/:name/:version/raw/*filename", PreviewRawController, :show

    get "/packages/:repository/:name/:version/readme-image/*filename",
        PreviewImageController,
        :show

    get "/packages/:repository/:name/:version", PackageController, :show

    get "/blog", BlogController, :index
    get "/blog/:slug", BlogController, :show

    get "/l/:short_code", ShortURLController, :show
  end

  scope "/dashboard", HexpmWeb.Dashboard do
    pipe_through :browser

    get "/profile", ProfileController, :index
    post "/profile", ProfileController, :update

    post "/profile/organizations/:organization", ProfileController, :update_membership_visibility

    get "/security", SecurityController, :index, as: :dashboard_security

    post "/security/change-password", SecurityController, :change_password,
      as: :dashboard_security

    post "/security/add-password", SecurityController, :add_password, as: :dashboard_security

    post "/security/remove-password", SecurityController, :remove_password,
      as: :dashboard_security

    post "/security/connect-github", SecurityController, :connect_github, as: :dashboard_security

    post "/security/disconnect-github", SecurityController, :disconnect_github,
      as: :dashboard_security

    post "/security/enable-tfa", SecurityController, :enable_tfa, as: :dashboard_security
    post "/security/disable-tfa", SecurityController, :disable_tfa, as: :dashboard_security

    get "/security/recovery-codes", SecurityController, :recovery_codes, as: :dashboard_security

    post "/security/rotate-recovery-codes", SecurityController, :rotate_recovery_codes,
      as: :dashboard_security

    post "/security/remove-tfa-app/:id", SecurityController, :remove_tfa_app,
      as: :dashboard_security

    post "/security/verify-tfa-code", SecurityController, :verify_tfa_code,
      as: :dashboard_security

    get "/invitations", InvitationController, :index
    post "/invitations/:organization/accept", InvitationController, :accept
    post "/invitations/:organization/decline", InvitationController, :decline
    post "/invitations/:organization/restore", InvitationController, :restore
    post "/invitations/:organization/block", InvitationController, :block
    post "/invitations/blocks/:organization/unblock", InvitationController, :unblock

    get "/email", EmailController, :index
    post "/email", EmailController, :create
    delete "/email", EmailController, :delete
    post "/email/primary", EmailController, :primary
    post "/email/public", EmailController, :public
    post "/email/resend", EmailController, :resend_verify
    post "/email/gravatar", EmailController, :gravatar
    post "/email/options", EmailController, :update_options

    get "/repos", OrganizationController, :redirect_repo
    get "/repos/*glob", OrganizationController, :redirect_repo
    get "/orgs", OrganizationController, :new
    post "/orgs", OrganizationController, :create
    get "/orgs/:dashboard_org", OrganizationController, :show
    post "/orgs/:dashboard_org", OrganizationController, :update
    get "/orgs/:dashboard_org/members", OrganizationController, :members
    post "/orgs/:dashboard_org/tfa", OrganizationController, :configure_tfa
    get "/orgs/:dashboard_org/keys", OrganizationController, :keys
    get "/orgs/:dashboard_org/packages", OrganizationController, :packages
    get "/orgs/:dashboard_org/audit-logs", OrganizationController, :audit_logs
    get "/orgs/:dashboard_org/sso", OrganizationController, :sso, log: false
    post "/orgs/:dashboard_org/sso", OrganizationSSOController, :configure, log: false
    post "/orgs/:dashboard_org/sso/test", OrganizationSSOController, :test, log: false
    post "/orgs/:dashboard_org/sso/enable", OrganizationSSOController, :enable, log: false
    post "/orgs/:dashboard_org/sso/disable", OrganizationSSOController, :disable, log: false
    post "/orgs/:dashboard_org/sso/delete", OrganizationSSOController, :delete, log: false
    post "/orgs/:dashboard_org/sso/rotate", OrganizationSSOController, :rotate, log: false
    post "/orgs/:dashboard_org/sso/promote", OrganizationSSOController, :promote, log: false
    post "/orgs/:dashboard_org/sso/unlink", OrganizationSSOController, :unlink, log: false
    post "/orgs/:dashboard_org/sso/jit", OrganizationSSOController, :configure_jit
    post "/orgs/:dashboard_org/sso/scim", OrganizationSSOController, :configure_scim

    post "/orgs/:dashboard_org/sso/scim/generate",
         OrganizationSSOController,
         :generate_scim_token

    post "/orgs/:dashboard_org/sso/scim/delete", OrganizationSSOController, :delete_scim_token

    post "/orgs/:dashboard_org/sso/enforcement",
         OrganizationSSOController,
         :configure_enforcement

    post "/orgs/:dashboard_org/sso/enforcement/member",
         OrganizationSSOController,
         :set_member_enforcement

    post "/orgs/:dashboard_org/sso/domains", OrganizationSSOController, :add_domain
    post "/orgs/:dashboard_org/sso/domains/verify", OrganizationSSOController, :verify_domain
    post "/orgs/:dashboard_org/sso/domains/remove", OrganizationSSOController, :remove_domain

    get "/orgs/:dashboard_org/billing", OrganizationController, :billing
    get "/orgs/:dashboard_org/danger-zone", OrganizationController, :danger_zone
    post "/orgs/:dashboard_org/leave", OrganizationController, :leave
    post "/orgs/:dashboard_org/billing-token", OrganizationController, :billing_token
    post "/orgs/:dashboard_org/cancel-billing", OrganizationController, :cancel_billing
    post "/orgs/:dashboard_org/resume-billing", OrganizationController, :resume_billing
    post "/orgs/:dashboard_org/update-billing", OrganizationController, :update_billing
    post "/orgs/:dashboard_org/create-billing", OrganizationController, :create_billing
    post "/orgs/:dashboard_org/add-seats", OrganizationController, :add_seats
    post "/orgs/:dashboard_org/remove-seats", OrganizationController, :remove_seats
    post "/orgs/:dashboard_org/void-invoice", OrganizationController, :void_invoice
    post "/orgs/:dashboard_org/change-plan", OrganizationController, :change_plan
    post "/orgs/:dashboard_org/keys", OrganizationController, :create_key
    delete "/orgs/:dashboard_org/keys", OrganizationController, :delete_key
    delete "/orgs/:dashboard_org/keys/all", OrganizationController, :delete_all_keys

    get "/orgs/:dashboard_org/workload-identities", OrganizationController, :workload_identities

    post "/orgs/:dashboard_org/workload-identities",
         OrganizationController,
         :create_workload_identity

    get "/orgs/:dashboard_org/workload-identities/:id/edit",
        OrganizationController,
        :edit_workload_identity

    put "/orgs/:dashboard_org/workload-identities/:id",
        OrganizationController,
        :update_workload_identity

    delete "/orgs/:dashboard_org/workload-identities/:id",
           OrganizationController,
           :delete_workload_identity

    get "/orgs/:dashboard_org/invoices/:id", OrganizationController, :show_invoice
    post "/orgs/:dashboard_org/invoices/:id/pay", OrganizationController, :pay_invoice
    post "/orgs/:dashboard_org/profile", OrganizationController, :update_profile

    get "/orgs/:dashboard_org/policies", OrganizationController, :policies
    get "/orgs/:dashboard_org/policies/new", OrganizationController, :new_policy

    get "/orgs/:dashboard_org/policies/package-suggestions",
        OrganizationController,
        :policy_package_suggestions

    get "/orgs/:dashboard_org/policies/version-suggestions",
        OrganizationController,
        :policy_version_suggestions

    get "/orgs/:dashboard_org/policies/advisory-suggestions",
        OrganizationController,
        :policy_advisory_suggestions

    post "/orgs/:dashboard_org/policies", OrganizationController, :create_policy
    get "/orgs/:dashboard_org/policies/:name", OrganizationController, :edit_policy
    post "/orgs/:dashboard_org/policies/:name", OrganizationController, :update_policy
    delete "/orgs/:dashboard_org/policies/:name", OrganizationController, :delete_policy

    get "/keys", KeyController, :index
    delete "/keys", KeyController, :delete
    delete "/keys/all", KeyController, :delete_all
    post "/keys", KeyController, :create

    get "/sessions", SessionController, :index
    delete "/sessions", SessionController, :delete

    get "/audit-logs", AuditLogController, :index

    get "/delete-account", DeleteAccountController, :show
    post "/delete-account", DeleteAccountController, :create
    get "/delete-account/confirm", DeleteAccountController, :confirm
    post "/delete-account/confirm", DeleteAccountController, :confirm_delete

    get "/admin", AdminController, :index
    get "/admin/audit-log", AdminController, :audit_log
    get "/admin/reports", AdminController, :reports
    get "/admin/reports/:id", AdminController, :report
    post "/admin/reports/:id", AdminController, :triage_report
    get "/admin/lookup", AdminController, :lookup
    get "/admin/users/:name", AdminController, :user
    post "/admin/users/:name/impersonate", AdminController, :impersonate
    get "/admin/packages/:repository/:name", AdminController, :package
    get "/admin/organizations/:name", AdminController, :organization
    get "/admin/tasks/:task", AdminController, :show
    post "/admin/tasks/:task", AdminController, :run
  end

  scope "/dashboard", HexpmWeb.Dashboard do
    pipe_through :browser_api

    post "/billing-api/*path", BillingProxyController, :proxy
  end

  scope "/", HexpmWeb do
    get "/sitemap.xml", SitemapController, :main
    get "/docs_sitemap.xml", SitemapController, :docs
    get "/hexsearch.xml", OpenSearchController, :opensearch
    get "/installs/hex.ez", InstallController, :archive
    get "/feeds/blog.xml", FeedsController, :blog
  end

  # GitHub secret scanning alert endpoint — no auth, exempt from Plugs.Attack
  # throttling per the partner program agreement. Signature verification is
  # handled in the controller.
  scope "/api/github", HexpmWeb.API, as: :api_github do
    pipe_through [:accepts_json]

    post "/secret-scanning", GitHubSecretScanningController, :create
  end

  scope "/api", HexpmWeb.API, as: :api do
    pipe_through :upload

    for prefix <- ["/", "/repos/:repository"] do
      scope prefix do
        post "/publish", ReleaseController, :publish
        post "/packages/:name/releases", ReleaseController, :create
        post "/packages/:name/releases/:version/docs", DocsController, :create
      end
    end
  end

  scope "/api", HexpmWeb.API, as: :api do
    pipe_through :api

    get "/", IndexController, :index

    get "/users/me", UserController, :me
    get "/users/me/audit-logs", UserController, :audit_logs
    get "/users/:name", UserController, :show
    # NOTE: Deprecated (2018-05-21)
    get "/users/:name/test", UserController, :test

    get "/orgs", OrganizationController, :index
    get "/orgs/:organization", OrganizationController, :show
    post "/orgs/:organization", OrganizationController, :update
    get "/orgs/:organization/audit-logs", OrganizationController, :audit_logs

    get "/orgs/:organization/members", OrganizationUserController, :index
    post "/orgs/:organization/members", OrganizationUserController, :create
    get "/orgs/:organization/members/:name", OrganizationUserController, :show
    post "/orgs/:organization/members/:name", OrganizationUserController, :update
    delete "/orgs/:organization/members/:name", OrganizationUserController, :delete

    get "/repos", RepositoryController, :index
    get "/repos/:repository", RepositoryController, :show

    for prefix <- ["/", "/repos/:repository"] do
      scope prefix do
        get "/packages", PackageController, :index
        get "/packages/:name", PackageController, :show
        get "/packages/:name/audit-logs", PackageController, :audit_logs

        get "/packages/:name/releases/:version", ReleaseController, :show
        delete "/packages/:name/releases/:version", ReleaseController, :delete

        get "/packages/:name/releases/:version/staged", StagedReleaseController, :show,
          assigns: %{staged_kind: "release"}

        get "/packages/:name/releases/:version/docs/staged", StagedReleaseController, :show,
          assigns: %{staged_kind: "docs"}

        post "/packages/:name/retire", RetirementController, :create_all
        post "/packages/:name/releases/:version/retire", RetirementController, :create
        delete "/packages/:name/releases/:version/retire", RetirementController, :delete

        get "/packages/:name/releases/:version/docs", DocsController, :show
        delete "/packages/:name/releases/:version/docs", DocsController, :delete

        get "/packages/:name/owners", OwnerController, :index
        get "/packages/:name/owners/:username", OwnerController, :show
        put "/packages/:name/owners/:username", OwnerController, :create
        delete "/packages/:name/owners/:username", OwnerController, :delete
      end
    end

    for prefix <- ["/", "/orgs/:organization"] do
      scope prefix do
        get "/keys", KeyController, :index
        get "/keys/:name", KeyController, :show
        post "/keys", KeyController, :create
        delete "/keys", KeyController, :delete_all
        delete "/keys/:name", KeyController, :delete
      end
    end

    post "/short_url", ShortURLController, :create
    get "/auth", AuthController, :show

    post "/oauth/organization_authorization", SSOAuthorizationController, :create
  end

  scope "/api", HexpmWeb.API, as: :api do
    pipe_through :oauth

    post "/oauth/token", OAuthController, :token
    post "/oauth/device_authorization", OAuthController, :device_authorization
    post "/oauth/revoke", OAuthController, :revoke
    post "/oauth/revoke_by_hash", OAuthController, :revoke_by_hash

    get "/oidc/audience", OIDCController, :audience
  end

  scope "/api", HexpmWeb.API, as: :api do
    pipe_through :varsel

    get "/users/:name/contact", UserContactController, :show
  end

  scope "/scim/v2", HexpmWeb.SCIM do
    pipe_through :scim

    get "/ServiceProviderConfig", DiscoveryController, :service_provider_config
    get "/ResourceTypes", DiscoveryController, :resource_types
    get "/Schemas", DiscoveryController, :schemas
    get "/Users", UserController, :index
    post "/Users", UserController, :create
    get "/Users/:id", UserController, :show
    put "/Users/:id", UserController, :update
    patch "/Users/:id", UserController, :patch
    delete "/Users/:id", UserController, :delete
    match :*, "/*path", DiscoveryController, :not_found
  end

  if Mix.env() in [:dev, :test, :hex] do
    scope "/repo", HexpmWeb do
      get "/names", TestController, :names
      get "/versions", TestController, :versions
      get "/installs/hex-1.x.csv", TestController, :installs_csv

      for prefix <- ["/", "/repos/:repository"] do
        scope prefix do
          get "/packages/:package", TestController, :package
          get "/tarballs/:ball", TestController, :tarball
        end
      end

      get "/repos/:repository/policies/:name", TestController, :policy
    end

    scope "/api", HexpmWeb do
      pipe_through :api

      post "/user", TestController, :user
      post "/key", TestController, :key
      post "/repo", TestController, :repo
      post "/oauth_client", TestController, :oauth_client
      post "/oauth_token", TestController, :oauth_token

      if Mix.env() == :hex do
        post "/organization_tfa", TestController, :organization_tfa
      end

      post "/oauth_device_authorize", TestController, :oauth_device_authorize
      get "/oauth_device_pending", TestController, :oauth_device_pending
    end
  end

  if Mix.env() == :test do
    scope "/_test", HexpmWeb do
      pipe_through :browser

      get "/raise", TestController, :raise_error
      get "/exit", TestController, :exit_process
      get "/throw", TestController, :throw_value
    end
  end

  scope "/" do
    pipe_through [:browser, :admin]
    live_dashboard("/db", metrics: HexpmWeb.Telemetry)
  end

  def user_path(%User{organization: nil} = user) do
    ~p"/users/#{user}"
  end

  def user_path(%User{organization: %Organization{} = organization}) do
    ~p"/orgs/#{organization}"
  end
end
