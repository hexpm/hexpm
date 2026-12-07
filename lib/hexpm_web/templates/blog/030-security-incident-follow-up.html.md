## Security incident follow-up

<div class="subtitle"><time datetime="2026-12-07T00:00:00Z">7 December, 2026</time> · by Eric Meadows-Jönsson</div>

On November 24 we [reported](/blog/security-incident-on-hexpm) that someone had exploited a vulnerability in hex.pm and run commands on our web servers. At the time we didn't know who it was or what they had done, and we wrote that we couldn't rule out that account data had been read. We now know who it was, we have their logs, and we have compared those logs with ours. This post covers what we found, what is still unknown, and what we have improved.

In short: the requests came from a security researcher's AI agent, which was meant to test a local copy of hex.pm and ran against the real one. The commands it ran printed configuration and parts of some secrets and wrote a test page. We found no command that touched the database or user data.

### Who it was

On November 23 at 19:07 UTC, 51 minutes after the first exploit request, we received a vulnerability report from a security researcher describing the same bug. The report said no payload had been sent to hex.pm. We asked whether the attacking address was theirs. The next day they confirmed that it was: an AI agent they were running to prepare the proof of concept for the report had run it against hex.pm, from a server they rent. They later confirmed that the second address in our logs was their own internet connection.

They have cooperated since then. They sent us the command journal and shell history of the server the agent used, its login records for the hour of the incident, the log of the agent's tool calls, and the script it used to download packages.

### What the agent did

We matched their logs against our load balancer logs and error reports.

* **Every exploit request is accounted for.** Each of the 69 exploit requests in our logs matches a command in their server's journal, by the port the remote shell connected back to and by time, within 48 seconds.
* **The commands looked at the system and its configuration.** They identified the system (user, hostname, operating system, cloud project, service account), listed the names of our configuration variables, and printed the database address with the password masked. They printed one secret in full, the cookie our servers use to talk to each other, and the first characters of three others. They wrote a test page into the website's static files, which was publicly reachable from 18:27:28 UTC until we replaced the servers a few minutes later.
* **No command queried the database**, read files in bulk, requested a cloud access token or uploaded anything from our servers.
* **One shell was opened by a person.** At 18:21:40 UTC the researcher logged in to their server and opened one of the remote shells by hand, for 76 seconds. They say they were checking that the shell worked. There is no record of what was typed.
* **Nobody else used their server.** All 116 logins to it during that hour came from the researcher's own address with one key.
* **The same address had made requests before the incident.** From November 19 it made 215 requests to public pages and public API endpoints on hex.pm and downloaded 313 public packages from repo.hex.pm to build a test corpus. None of those requests went to a private repository.

### Was user data read?

We found no evidence that it was, and the evidence we have rules out a bulk read.

* **None of the 69 logged commands reads from the database.**
* **The database's own counters show no full table scan.** Our monitoring samples PostgreSQL's per-table read statistics every 30 seconds. Between 18:14 and 18:38 UTC on November 23 they show no full scan of the tables that hold accounts, emails, API keys, sessions or audit logs, and index reads stayed inside the range of the three hours before. Reading a whole table would have shown up there.
* **We found no unexplained changes.** We restored a copy of the database from 18:13:59 UTC and compared every row with the live database. Every difference is explained by our audit log, our background jobs or our own actions.

Three things can't be recovered. The agent's conversation wasn't kept, so we have its commands but not its reasoning. The output of the commands wasn't kept either. And nothing recorded what was typed in the 76-second shell. A read of a few individual records in that shell can't be excluded, so the advice from our first post stands: if you haven't changed your hex.pm password and replaced your two-factor authentication secret, please do.

The researcher has confirmed that they deleted the data from our servers that they held.

### Registry signing keys we can rotate and revoke

The key that signs the registry was readable by the compromised servers. The log shows the agent printed only the first line of the key file, which is the same for every key of that type. We are replacing the key anyway, and have changed how registry signing works so that the next replacement takes minutes and doesn't require client changes.

The old design had one long-lived key, stored where the web servers could read it, with the public half built into every Hex client. Replacing it meant releasing new versions of Hex, rebar3 and Gleam and waiting for everyone to update. With the new design we can add a signing key, rotate to it, or revoke a compromised one by publishing a signed list, and every client picks it up on its next request. It is described in [the specification](https://github.com/hexpm/specifications/blob/main/registry-signing-keys.md):

* **Signing keys are held in a key management service.** Our servers can ask for a signature but can't read the key.
* **Clients learn the signing keys from a signed list.** We can add or revoke a signing key by publishing a new list, without a client release. The list expires 30 days after it's signed and is signed again every week.
* **The list is signed by a second key, and that one by root keys kept offline** on hardware tokens. Only the root keys are built into clients.

To use it, update your client:

* **Hex.** Update to 2.8.0 with `mix local.hex --force`.
* **rebar3.** Update to 3.28.1. If you installed rebar3 with `rebar3 local install`, run `rebar3 local upgrade`. Otherwise replace your `rebar3` file with the one from [the 3.28.1 release](https://github.com/erlang/rebar3/releases/tag/3.28.1), or update it through your package manager.
* **Gleam.** There is no release with the new design yet. We expect one shortly and will update this post when it is out.

Until then the registry is also signed with the old key, which Gleam and older versions of Hex and rebar3 verify with. The old key stops signing one month after the Gleam release.

### What else we have improved

During the incident we couldn't answer "what did they run" or "what did they read" from our own systems, and the servers held more access than they needed. Most of the work since has gone into those two things.

* **No more long-lived cloud storage keys.** Our web servers, workers, backups and dashboards no longer hold AWS access keys. They get short-lived credentials tied to their identity, and the old keys are deleted. The storage permissions for hex.pm are narrower too: the servers can read and write packages and registry files, but can't change the bucket's settings or write the lists of signing keys described above.
* **All other credentials the servers held were replaced**, including the secrets the agent printed parts of.
* **We log every program started in our containers**, with its arguments and parent process. A shell opened by an exploit, and each command run in it, would now be recorded.
* **We log database sessions, network flows and reads of private storage.**
* **We get an alert when someone reads the whole email or API key table.**
* **The servers' filesystem is read-only**, apart from temporary directories, so an exploit can't drop files into the website the way this one did.
* **Outbound connections are limited to the ports the servers need**, so a remote shell to an arbitrary port fails.
* **We log every outbound connection** with the process that opened it.
* **We log every statement that reads the account tables**, without its parameter values.

### The same bug in other software

The root cause of the exploit was decoding data from an untrusted source with Erlang's `binary_to_term`. We looked for the same pattern elsewhere and reported what we found. Fixes were released for Ash ([CVE-2026-124283](https://cna.erlef.org/cves/CVE-2026-124283.html)) and Flop ([CVE-2026-130411](https://cna.erlef.org/cves/CVE-2026-130411.html)), and Plausible published [an advisory](https://github.com/plausible/analytics/security/advisories/GHSA-g297-gc38-5wjr) for the same pattern.

We strongly advise developers to:

1. Stop decoding data from untrusted sources with `binary_to_term`. Other formats, such as JSON, are now part of the Erlang and Elixir standard libraries.
2. If you can't migrate right away, validate the decoded data and make sure it contains no structs, or only structs from an explicit allow list.

Libraries like Plug also use `binary_to_term`, but they sign and optionally encrypt the data, so their use of it isn't open to this attack.

We also released patches for the libraries the exploit chained through ([CVE-2026-133555](https://cna.erlef.org/cves/CVE-2026-133555.html)) as an extra safeguard, although those libraries aren't vulnerable themselves.

### Authorities

We reported the incident to IMY, the Swedish data protection authority, to ENISA and CSIRT Sweden through the EU's reporting platform, and to CISA in the United States. IMY, ENISA and CSIRT Sweden have received the findings in this post, and we are following up with CISA. We didn't open a criminal case, because the researcher cooperated fully.

### Questions

If you have questions or see anything unusual in your account, write to [support@hex.pm](mailto:support@hex.pm). Security reports go to [security@hex.pm](mailto:security@hex.pm).
