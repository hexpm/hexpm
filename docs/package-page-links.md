# Package page link index

A package can publish a guide on HexDocs without shipping its Markdown
source in the package. For example, the [syn README](https://readme.hex.pm/syn/3.7.0)
links to `REGISTRY.md`. Its [Registry guide](https://syn.hexdocs.pm/3.7.0/registry.html)
has a different filename. The [indexer](../lib/hexpm/hexdocs/link_index.ex)
records the HTML paths and the evidence for matching them to package links.
Building the index doesn't change page rendering.

## Package metadata

Publishers can include two optional fields in the package tarball metadata.
The [release metadata changeset](../lib/hexpm/repository/release_metadata.ex)
validates them for direct and staged releases. A docs upload leaves them
intact. A package replacement that omits them clears them.

`source_url_pattern` is an HTTPS URL of at most 2,048 bytes with one
`%{path}` in its path. Omit credentials, the query string and the line
fragment. For example, use `https://github.com/acme/demo/blob/v1.0.0/%{path}`.

`source_paths` is a list of up to 256 four-string lists, at most 16,384
bytes as JSON. Each entry gives the packaged document, normalized relative
target, repository-relative destination and type. For example,

```json
[
  ["README.md", "../LICENSE", "LICENSE", "file"],
  ["README.md", "examples", "pkg/examples", "directory"]
]
```

Use a [recognized package document](../lib/hexpm/docs/files.ex) and decoded
paths with forward slashes. The destination must stay inside the repository.
The type is `file` or `directory`. A document and target pair must identify
one destination and type. Emit entries in sorted order.

Entries require a GitHub or GitLab blob URL or a Bitbucket source URL with
a single path segment for the revision. For a project in a subdirectory,
use a full 40-character lowercase commit SHA followed by the project
directory and `/%{path}`. For example, the entries above apply to
`https://github.com/acme/demo/blob/0123456789abcdef0123456789abcdef01234567/pkg/%{path}`.
Without a known boundary between revision and directory, omit the entries.
A branch like `release-1.0/hotfix` could otherwise lose part of its name.

## Documentation archive

A generator can include `hexdocs-links.json` at the archive root. The
indexer accepts version 1 up to 1,000,000 bytes. All three collections are
optional. This example uses a README containing the following line
without a trailing newline.

```markdown
[Introduction](intro) and [Dependency](dependency)
```

```json
{
  "version": 1,
  "guides": {"guides/intro.md": "getting-started.html"},
  "sha256": {"README.md": "af38e946269c770c73e10e378e04dbea6436ae9f4c3d2b41a61024c0678eb752"},
  "links": [
    {
      "source": "README.md",
      "href": "intro",
      "target": {"page": "getting-started.html", "fragment": "setup"}
    },
    {
      "source": "README.md",
      "href": "dependency",
      "target": {"package": "phoenix_ecto", "version": "4.7.0", "page": "main.html"}
    }
  ]
}
```

Guide keys are source paths. Local pages must exist in the archive.
Use the original href and the lowercase SHA-256 of the original document
bytes before Markdown processing. Outgoing links apply only to a document
with the same digest. Dependency targets require a package and an exact
version. Conflicting destinations for one source and href are ambiguous.

If the manifest is absent or invalid, the indexer still examines HTML.
It matches a guide's footer to this package and version on Hex Preview.
A matching heading source URL can supply a repository pattern. When
footers are absent, matching a heading against a known package document
can establish the shared prefix for other guides. This lookup can happen
after Preview has identified the package documents.

The indexer skips HTML parsing for pages over 2,000,000 bytes and stores
an empty index above 20,000 HTML pages or 4,000,000 encoded index bytes.
An empty index counts as processed.

## Backfill

Start with an empty `release_doc_links` table. Wait for the migration and
for all web and worker processes running the previous build to exit.
Only the [backfill worker](../lib/hexpm/hexdocs/workers.ex) creates rows.
Uploads refresh existing rows after writing versioned files. Deleting docs
removes the row. Starting early lets an older worker replace docs without
refreshing an index or pick up a job it doesn't recognize.

From the release console, start with a small batch in staging. Repeat the
same procedure in production after verifying staging.

```elixir
alias Hexpm.AdminTasks
alias Hexpm.Repository.Releases
ids = Releases.missing_doc_links(0, 5)
{:ok, batch} = AdminTasks.backfill_doc_links(limit: 5)
```

The [scan](../lib/hexpm/repository/releases.ex) selects the latest stable
release of each package, falling back to a prerelease. It requires docs
and at least one Markdown package page in `release_doc_files`. Each release
gets a separate priority 9 job in the heavy queue. The returned `enqueued`
count excludes duplicate jobs. Wait for the pilot jobs to finish and inspect
the rows with `Enum.map(ids, &Releases.doc_links/1)`. Check guide mappings
against published pages and compare the stored checksum with the SHA-256
of the docs archive. Check upload delays, job duration and storage traffic.

When `batch.after_id` is an integer, continue with the following command.
Each call schedules at most 50 jobs. Stop calling it to pause and retain
the cursor to resume. Leave the heavy queue running for uploads.

```elixir
{:ok, batch} = AdminTasks.backfill_doc_links(after_id: batch.after_id)
```

A nil cursor ends the scan. After the jobs finish, run
`Releases.missing_doc_links(0, 50)` to check for failed or newly eligible
releases. Repeat from zero to pick them up. Completed rows are skipped.

Backfill never writes served files. Under the package lock it checks that
the archive hasn't changed and each expected versioned object has a write
time later than the archive. Missing files and equal or older timestamps
leave the row absent. Inspect the upload and storage timestamps before
retrying. A new archive can exist while its upload is pending or failed.
Check discarded jobs for `Hexpm.Hexdocs.Workers.BackfillLinks` and resolve
unexpected gaps before enabling rendering.

To roll back to a build without the worker, stop scheduling batches and
drain or cancel pending backfill jobs first. Keep the table. Before resuming,
identify and invalidate any rows affected by uploads or deletions during
the rollback. A missing-row scan can't repair stale rows.
