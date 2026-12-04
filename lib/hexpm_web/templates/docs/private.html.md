## Private packages and organizations

With an organization you can publish and fetch private packages from Hex.pm and you can control exactly which users have access to the packages. To administer any organizations you are a member of go to the [dashboard](/dashboard). Go to the [sign up form](/dashboard/orgs) to create an organization.

### Add an organization to Mix

The organization's packages are namespaced under the organization's repository. Only members of the organization have access to the repository's packages. For development, authenticate as a user and you will automatically have access to the repositories of all organizations you are a member of:

```nohighlight
$ mix hex.user auth
```

[Sign up](/signup) first if you do not have a user yet.

Hex 2.6.0 and later require `--key` in `mix hex.organization auth`. Authenticate as a user with `mix hex.user auth` for development, or generate an organization key for CI as described below.

### Publishing a private package

To publish a package simply to your organization add the `--organization` flag to the `$ mix hex.publish --organization acme` command. You can also configure a package to belong to a specific organization, add the `organization: "acme"` option to the package configuration:

```elixir
defp package() do
  [
    organization: "acme",
    ...
  ]
end
```

### Using private packages as dependencies

A private package can only depend on packages from its own repository and from the global `"hexpm"` repository where all public packages belong. You specify a package should be fetched from a specific organization's repository with the `:organization` option on the dependency declaration, if this option is not included it is assumed the package belongs to the global repository. For example:

```elixir
defp deps() do
  [
    # This package will be fetched from the global repository
    {:ecto, "~> 3.15"},
    # This package will be fetched from the acme organization's repository
    {:secret, "~> 1.0", organization: "acme"},
  ]
end
```

### Authenticating on CI and build servers

You can generate repository authentication keys manually with the `mix hex.organization key` task. This can then be used to fetch packages on your CI servers without signing in on them.

Run the following command on your local machine after signing in with `mix hex.user auth`:

```nohighlight
$ mix hex.organization key acme generate
hex_6af82b560397892fbd50c55444f0f9d4206885fb
```

You can also generate organizations keys on your organization's [dashboard](/dashboard). An API key, such as one in `HEX_API_KEY`, can't generate another key.

Copy the returned key and authenticate with it on your build server, right before fetching dependencies:

```nohighlight
$ mix hex.organization auth acme --key hex_6af82b560397892fbd50c55444f0f9d4206885fb
```

Hex 2.6.0 and later exchange the key for a token and use that token for about 25 minutes without refreshing it, so run the command right before `mix deps.get`.

An organization key authenticates as the organization rather than as a person, so it keeps working when the organization requires [single sign-on](/docs/organization-sso). A personal key does not, unless the organization chose to allow one. For automation, generate an organization key.

See [keys](/docs/keys#organization-keys) for the permissions an organization key can have and which roles can grant them.
