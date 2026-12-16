## Package pages

Hex.pm displays the README from the package version you're viewing. If that version doesn't include a README, you'll see the package description instead. You can also include a changelog, license and other files that readers can open from the package page.

The package page and [HexDocs](https://hexdocs.pm/) use separate uploads. Changing your README on GitHub or republishing the documentation on HexDocs won't change the README in an existing package.

### Choosing which files appear

Put each file at the top level of the package. For example, Hex.pm recognizes `README.md` at the package root, but skips `docs/README.md` and `.github/README.md`.

| Tab | Recognized filenames without the extension |
|---|---|
| Readme | `README` |
| Changelog | `CHANGELOG` |
| License | `LICENSE` |
| Security | `SECURITY` |
| Threat Model | `THREAT_MODEL`, `THREAT-MODEL`, `THREATMODEL` |
| Support | `SUPPORT` |
| Acknowledgments | `ACKNOWLEDGMENTS`, `ACKNOWLEDGEMENTS` |

Hex.pm ignores capitalization when choosing a file. If several files match a tab, it prefers `.md`, then `.markdown`, then `.txt`, then a file without an extension. For example, if you include both `LICENSE.md` and `LICENSE`, the License tab displays `LICENSE.md`.

### Formatting your README

Hex.pm renders `.md` and `.markdown` files using GitHub Flavored Markdown. You can use tables, task lists and footnotes. For syntax highlighting, put the language name after the opening backticks of a fenced code block. Hex.pm removes unsupported HTML tags and attributes, including scripts and inline styles.

Files with a `.txt` extension or no extension appear as plain text. Hex.pm also falls back to plain text if a Markdown file takes too much time or memory to render. Files larger than 1,000,000 bytes aren't displayed.

### Linking to a section

To link to a heading in the same document, start the link with `#`. For example, this link jumps to the **Getting started** heading.

```markdown
[Get started](#getting-started)

## Getting started
```

Hex.pm lowercases the heading, replaces spaces with hyphens and removes characters other than ASCII letters, digits and hyphens. Use distinct headings so each link points to one section. To share a section, follow the link on the package page and copy the URL from your browser.

### Relative links and images

Relative paths start at the package root. If your package contains `README.md`, `CHANGELOG.md` and `assets/logo.png`, you can use these paths in your README.

```markdown
[Release notes](CHANGELOG.md)
![Project logo](assets/logo.png)
```

The link opens the Changelog tab for the version you're viewing. The image comes from that version of the package. You can start a path with `./` or a single `/`. Match the filename's capitalization exactly, including the extension.

A link to a file displayed in a tab opens that tab. For other links, Hex.pm checks the selected version's HexDocs pages. You can link directly to a published HTML file such as `setup.html`. If Hex.pm can match a source file to a published guide, `[Guide](guides/setup.md)` opens the rendered guide even when the package includes its Markdown source.

If there's no matching page, Hex.pm looks for the exact file in the package.

For public packages, Hex.pm can also link to the source repository. Set `:source_url` in your Mix project to show a Source link on the package page. Under `:docs`, set `:source_ref` to the release tag, branch or commit. If the project is in a subdirectory, set `:source_directory` to its path relative to the repository root.

```elixir
def project do
  [
    app: :demo,
    version: @version,
    source_url: "https://github.com/acme/project",
    docs: [
      source_ref: "v#{@version}",
      source_directory: "apps/demo"
    ]
  ]
end
```

With these settings, `[License](../LICENSE)` points to `apps/LICENSE` at the release tag. Omit `:source_directory` for a project at the repository root. An explicit `:source_url_pattern` under `:docs` supplies the full file URL, including any subdirectory.

If the release and its documentation don't identify the repository, Hex.pm looks for a single GitHub or GitLab project labeled `GitHub`, `GitLab`, `Repository`, `Source` or `Source Code` in your package links. It ignores capitalization in these labels.

On [GitHub](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-readmes#relative-links-and-image-paths-in-markdown-files), relative links follow the branch you're viewing. Hex.pm uses the revision it can identify for the release, which may be the default branch. The file may have moved or been deleted. If a link uses `../` to leave the package directory, Hex.pm needs to know where that directory sits in the repository. If Hex.pm can't determine a destination, it displays the link text without a link.

For private packages, Hex.pm skips the source repository lookup. Readers need access to the package to open its files.

Use a full HTTPS URL to link to a directory or choose a specific destination. For example, this link opens [Tesla's Client guide](https://tesla.hexdocs.pm/1.23.0/0-client.html) for version 1.23.0 even after a new version comes out.

```markdown
[Client guide](https://tesla.hexdocs.pm/1.23.0/0-client.html)
```

Hex.pm looks for images in the package first. If an image is missing from a public package, Hex.pm can load it from the source repository. Include images in your package to keep them available with that version.

Hex.pm loads images through an image proxy. For an image hosted elsewhere, use an HTTPS URL that serves the image directly and works without signing in. To show different images in light and dark themes, add `#gh-light-mode-only` or `#gh-dark-mode-only` to the image path.

### Checking a published package

Open **Versions** on the package page and choose **Browse files** next to the version you're checking. If a document or image is missing, check which files you include when publishing with [Mix](/docs/publish) or [Rebar](/docs/rebar3-publish). Include the missing file in your next release or change the link to a full URL.
