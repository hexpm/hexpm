## Publishing a package

Publishing a package to Hex consists of registering a Hex user, adding metadata to the project's `mix.exs` file, and finally submitting the package with a `mix` task.

### Registering a Hex user

[Sign up](/signup) with a username, your email and a password. The email is used to confirm your identity during signup, as well as to contact you in case there is an issue with one of your packages. The email will never be shared with a third party.

Check your inbox for the confirmation email and follow the enclosed link, then authenticate the Hex client with your account:

```nohighlight
$ mix hex.user auth
```

### Naming your package

Before publishing, you will have to choose the name of your package. Remember that packages published to Hex are public and can be accessed by anyone in the community. It is also the responsibility of the community to pick and encourage good package names. Here are some tips:

  * Avoid using offensive or harassing package names, nicknames, or other identifiers that might detract from a friendly, safe, and welcoming environment for all.
  * If you are providing functionality on top of an existing package, consider using that package name as a prefix. For example, if you want to add authentication to [Plug](https://github.com/elixir-lang/plug), consider calling your package `plug_auth` (or `plug_somename`) instead of `auth` (or `somename`).
  * Avoid namespace conflicts with existing packages. Plug owns the `Plug` namespace, if you have an authentication package for Plug use the namespace `PlugAuth` instead of `Plug.Auth`.
    * This guidelines holds for all of your modules, so if your package is `plug_auth` then all of your modules (except for special ones like mix tasks) should start with `PlugAuth.` (e.g. `PlugAuth.Utils`, `PlugAuth.User`). This is important because there can only be one module with a given name running in a BEAM system, and if multiple packages define the same module, then you cannot use both packages because only one version of the module will be used.

With a name in hand, it is time to add the proper metadata to your `mix.exs` file.

### Adding metadata to `mix.exs`

The package is configured in the `project` function in the project's `mix.exs` file. [See below](#example-mixexs-file) for an example file.

First, make sure that the `:version` property is correct. All Hex packages are required to follow [semantic versioning](http://semver.org/). While your package version is at major version "0", any breaking changes should be indicated by incrementing the minor version. For example, `0.1.0 -> 0.2.0`.

Fill in the `:description` property. It should be a sentence, or a few sentences, describing the package.

Under the `:package` property are some additional configuration options:

<dl class="dl-horizontal">
  <dt><code>:name</code></dt>
  <dd>The name of the package in case you want to publish the package with a different name than the application name. By default this is set to the same as the name of your OTP application (having the same value as `project.app`), written in snake_case (lowercase with underscores as word separator).</dd>
  <dt><code>:organization</code></dt>
  <dd>The organization the package belongs to. The package will be published to the organization repository, defaults to the global <code>"hexpm"</code> repository.</dd>
  <dt><code>:licenses</code></dt>
  <dd>A list of licenses the project is licensed under. This attribute is required. Valid license identifiers are available from <a href="https://spdx.org/licenses/">SPDX</a>. Custom licenses may use <code>LicenseRef-&lt;idstring&gt;</code> identifiers and should include the full license text in the package.</dd>
  <dt><code>:links</code></dt>
  <dd>A map where the key is a link name and the value is the link URL. Optional but highly recommended.</dd>
  <dt><code>:files</code></dt>
  <dd>A list of files and directories to include in the package. Defaults to standard project directories, so you usually don't need to set this property.</dd>
  <dt><code>:build_tools</code></dt>
  <dd>List of build tools that can build the package. It's very rare that you need to set this, as Hex tries to automatically detect the build tools based on the files in the package. If a <code>rebar</code> or <code>rebar.config</code> file is present Hex will mark it as able to build with rebar. This detection can be overridden by setting this field.</dd>
  <dt><code>:secret_scan</code></dt>
  <dd>Configuration for secret scanning (see <a href="#secret-scanning">Secret scanning</a> below). Supports <code>:ignore</code>, a list of file path globs whose findings are suppressed.</dd>
</dl>

You can also configure links for package pages and ExDoc in the `project` function.

<dl class="dl-horizontal">
  <dt><code>:source_url</code></dt>
  <dd>The HTTPS URL of the source repository root.</dd>
  <dt><code>:homepage_url</code></dt>
  <dd>An URL to the homepage of your application. This will be used to link back to your homepage from within the generated documentation.</dd>
</dl>

Hex and ExDoc read the following source link options from `:docs`.

<dl class="dl-horizontal">
  <dt><code>:source_ref</code></dt>
  <dd>The branch, tag or commit for this release, for example <code>"v#{@version}"</code>.</dd>
  <dt><code>:source_directory</code></dt>
  <dd>The project's directory relative to the repository root, for example <code>"apps/demo"</code>. Omit it for a project at the root.</dd>
  <dt><code>:source_url_pattern</code></dt>
  <dd>A custom file URL using <code>%{path}</code>. This overrides the inferred URL.</dd>
</dl>

Consult the [ExDoc documentation](https://github.com/elixir-lang/ex_doc#using-exdoc-with-mix) for more information on improving the generated documentation.

#### Dependencies

A dependency defined with no SCM (`:git` or `:path`) will be automatically treated as a Hex dependency. See the [Usage guide](/docs/usage) for more details.

Only Hex packages may be used as dependencies of the package. It is not possible to upload packages with Git dependencies. Additionally, only production dependencies will be included, just like how Mix will only fetch production dependencies when fetching the dependencies of your dependencies. Dependencies will be treated as production dependencies when they are defined with no `:only` property or with `only: :prod`.

#### Documentation

Include your README in the package along with any images or other files you want to keep available with that version. See [Package pages](/docs/package-pages) for supported filenames and how Hex.pm handles links and images.

Documentation is automatically published to [hexdocs.pm](https://hexdocs.pm) when you publish your package. If you only want to publish the package itself you can run `mix hex.publish package`, similarly if you want to (re)publish the documentation of an existing package version you can run `mix hex.publish docs`.

Before publishing documentation, Hex will build the documentation by running the `mix docs` task to make sure it is up to date. The main documentation tool for Elixir, `ex_doc` provides this task so if you add it as a dependency you don't have to do anything else to get automatic documentation builds when you publish your package. Check out the [documentation for ex_doc](https://hexdocs.pm/ex_doc/readme.html) for information on how to configure your docs, we recommend building your docs locally with `mix docs` before publishing them to Hex. Finally also take a look at the [Elixir guide for writing documentation](https://hexdocs.pm/elixir/writing-documentation.html) for suggestions and best practices.

If you want to use another documentation tool or do post-processing on the build from ex_doc you can alias the `docs` task, check the [task alias docs](https://hexdocs.pm/mix/Mix.html#module-aliases) for more information. Built documentation should be put in the `doc/` directory with at least an `index.html` file.

#### Example mix.exs file

```elixir
defmodule Postgrex.MixProject do
  use Mix.Project

  def project() do
    [
      app: :postgrex,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      description: description(),
      package: package(),
      deps: deps(),
      name: "Postgrex",
      source_url: "https://github.com/elixir-ecto/postgrex"
    ]
  end

  def application() do
    []
  end

  defp deps() do
    [
      {:decimal, "~> 2.0"},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp description() do
    "A few sentences (a paragraph) describing the project."
  end

  defp package() do
    [
      # This option is only needed when you don't want to use the OTP application name
      name: "postgrex",
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/elixir-ecto/postgrex"}
    ]
  end
end
```

### Submitting the package

After the package metadata and dependencies have been added to `mix.exs`, we are ready to publish the package with the `mix hex.publish` command:

```nohighlight
$ mix hex.publish
Publishing postgrex v0.1.0
  Dependencies:
    decimal ~> 2.0
  Excluded dependencies (not part of the Hex package):
    ex_doc
  Included files:
    lib/postgrex
    lib/postgrex/binary_utils.ex
    lib/postgrex/connection.ex
    lib/postgrex/protocol.ex
    lib/postgrex/records.ex
    lib/postgrex/types.ex
    mix.exs
Proceed? [Yn] Y
Published postgrex v0.1.0
```

Congratulations, you've published your package! It will appear on the [hex.pm](https://hex.pm/) site and will be available to add as a dependency in other Mix projects.

Please test your package after publishing by adding it as dependency to a Mix project and fetching and compiling it. If there are any issues, you can publish the version again with `mix hex.publish --replace` within one hour of publishing it, or within 24 hours of the package's first release. A publication can also be reverted with `mix hex.publish --revert VERSION`.

When running the command to publish a package, Hex will create a tar file of all the files and directories listed in the `:files` property. When the tarball has been pushed to the Hex servers, it will be uploaded to a CDN for fast and reliable access for users. Hex will also recompile the registry file that all clients will update automatically when fetching dependencies.

### Publishing from CI

Prefer [Workload Identity](/docs/workload-identity), sometimes also known as "Trusted Publishing", when your CI runs on GitHub Actions. Hex exchanges a short-lived OIDC identity token for a token that can only publish the package, so you don't store a long-lived key in CI secrets. Workload identities can't create a public package or publish its first release, so a public package must already exist. An organization's `write` workload identity can create packages in the organization's private repository.

You can also automate publishing with a [personal key](/docs/keys#personal-keys) that has permissions to publish packages:

1. On the [keys page](/dashboard/keys), select "Generate New Key".
2. Enter a key name, such as `publish-ci`.
3. Choose an expiration.
4. Under "Key permissions", check "Read" beneath "API", and "Publish" under "Write permissions". To limit the key to one package, check "Publish" next to that package instead. A key that can publish requires two-factor authentication on your account.
5. Select "Generate Key".

The key is shown once, when you generate it.

If you are publishing a package for your organization it is recommended to use a key for the organization instead of a personal key. Generate it on the organization's dashboard, or with this command after signing in with `mix hex.user auth`:

```nohighlight
$ mix hex.organization key acme generate --key-name publish-ci --permission api:read --permission publish:acme/mypackage
hex_161c0583d97d7ddcd3e617cc8acfda4d4587f6d3
```

Pass `--permission publish` instead to publish every package in the organization. See [keys](/docs/keys) for the other permissions and which roles can grant them.

Only a person signed in to Hex.pm can create a key, and an account with 2FA needs its 2FA code to do it. The keys pages ask for the code, or for your password if your account doesn't have 2FA, unless you verified in the last hour. `mix hex.organization key` creates keys with the OAuth token from `mix hex.user auth`, which needs the 2FA code for every change. A key can't create or revoke keys. [Staged publishing](#staged-publishing) doesn't add a step to creating a key; it applies when the key publishes.

Staged publishing doesn't stop a key with `api:write`, `owners`, `package:name` or `members` from adding an owner or organization member. The new owner or member can then publish with OAuth and their own 2FA code, and those releases aren't staged. Staged publishing only holds releases from keys that can't change owners or members.

If you use a key, give it only `publish:name` (`publish:acme/name` for an organization's package) and `api:read`, as in the example above.

Set the key in the `HEX_API_KEY` system environment variable. To publish the package without being prompted pass the `--yes` flag:

```nohighlight
$ HEX_API_KEY=hex_161c0583d97d7ddcd3e617cc8acfda4d4587f6d3 mix hex.publish --yes
```

*Note that care should be used when automating publishing because Hex can output important warnings or even recommendations on how to improve your package that will easily be missed when the process is automated.*

### Staged publishing

Staged publishing holds releases and documentation published with an API key or a workload identity until a person approves them. It's a package setting, and an organization can also require it for every package in its private repository, whatever the package setting, under Staged publishing in the organization dashboard. Publishing with your own account, which uses an OAuth token and your 2FA code, isn't held.

New public packages require approval by default. New packages in an organization's private repository start with it off, so they're held only when the organization requires it. Full package owners and owning organization admins change it under Settings > Staged publishing, which requires enrolled 2FA and fresh verification. Turning it off emails the full owners and owning organization admins.

While approval is required, Hex keeps each release and its documentation private as a staged release. A maintainer with 2FA opens it under Staged releases in the dashboard, checks the package and documentation checksums, and approves or rejects it. Approving and rejecting require fresh verification. Staged releases expire after seven days. `mix hex.publish --wait` opens the approval page and waits for the result.

During an incident, [emergency publishing mode](#emergency-publishing-mode) can require approval for every public package publish from an API key or workload identity.

### Emergency publishing mode

During an incident, registry operators can enable emergency publishing mode. All API keys, organization-key OAuth exchanges and workload identities then require human approval with fresh 2FA for releases and documentation of public packages, regardless of package settings. They can't revert public releases or documentation. Private repositories keep their package and organization settings. Human OAuth publishing with an OTP remains direct. A banner at the top of the website explains these requirements while the mode is active.

Staged releases are reviewed and approved as described under [staged publishing](#staged-publishing).

Adding owners and organization members works as it does outside emergency mode.

<a id="secret-scanning"></a>

### Secret scanning

Published packages are scanned for leaked credentials such as cloud keys, API tokens, and private keys. When a scan finds one, the package owners and the publisher are emailed so they can rotate it. Nothing else happens: the release is not blocked, revoked, or listed anywhere public, and Hex stores only a fingerprint and a masked preview of the value, never the value itself.

A credential in a published package is exposed the moment it ships, because the release is downloadable and mirrored, so rotating the credential is the fix even after the package is corrected.

If a package deliberately ships secret-like values, such as test fixtures, suppress those paths with the `:secret_scan` package option. Publishing this metadata requires Hex 2.6.0 or later:

```elixir
def project do
  [
    # ...
    package: [
      # ...
      secret_scan: [ignore: ["test/fixtures/**", "priv/certs/*.pem"]]
    ]
  ]
end
```

`:ignore` takes file path globs where `*` matches within a path segment, `**` spans separators, and `?` matches one non-separator character.
