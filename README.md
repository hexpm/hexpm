# Hexpm

[![CI](https://github.com/hexpm/hexpm/workflows/CI/badge.svg)](https://github.com/hexpm/hexpm/actions?query=workflow%3ACI)

API server and website for <https://hex.pm>.

The client lives in [hexpm/hex](https://github.com/hexpm/hex). User documentation is served at <https://hex.pm/docs> from `lib/hexpm_web/templates/docs/`.

## Getting started

```shell
docker compose up -d db
mix setup
iex -S mix phx.server
```

Hexpm is then available at <http://localhost:4000/>. See [CONTRIBUTING.md](CONTRIBUTING.md) for requirements, configuration and running the tests.

## Documentation

- [CONTRIBUTING.md](CONTRIBUTING.md): development setup, configuration and tests
- [docs/geolocation.md](docs/geolocation.md): the IP geolocation database behind audit log locations
- [docs/staged-publishing.md](docs/staged-publishing.md): rollout, storage and the emergency mode for staged publishing

## License

    Copyright 2015 Six Colors AB

    Licensed under the Apache License, Version 2.0 (the "License");
    you may not use this file except in compliance with the License.
    You may obtain a copy of the License at

        http://www.apache.org/licenses/LICENSE-2.0

    Unless required by applicable law or agreed to in writing, software
    distributed under the License is distributed on an "AS IS" BASIS,
    WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
    See the License for the specific language governing permissions and
    limitations under the License.
