# IP geolocation

The dashboard audit log (`/dashboard/audit-logs`) and sessions page (`/dashboard/sessions`) show the country of each IP. The country is looked up when the page renders, through the `:geo_impl` module.

Development uses `Hexpm.Geo.Local`, which needs no database. It resolves IPs from the `:geo_local_lookups` map in [`config/dev.exs`](../config/dev.exs), where localhost is mapped by default; add entries there to try other countries. Tests use `Hexpm.Geo.Mock`.

Production uses `Hexpm.Geo.Geolix`, which reads an MMDB IP-to-country database with [geolix](https://hex.pm/packages/geolix). The database is the free [DB-IP IP-to-Country Lite](https://db-ip.com/db/download/ip-to-country-lite) file, licensed CC BY 4.0. The attribution is rendered on the page. Any MaxMind-compatible MMDB file also works.

## Docker image

The [`Dockerfile`](../Dockerfile) runs `mix download_geoip` and bundles the database into the release as `priv/geoip/country.mmdb`, which the app finds without configuration. DB-IP publishes a new file each month, and the build downloads the current one when that layer is rebuilt, or the previous month's when the current one isn't published yet. Pass `--build-arg GEOIP_MONTH=YYYY-MM` to pin a release, which also rebuilds the layer.

## Other deployments

Download the database and point Hexpm at it:

```shell
mix download_geoip
export HEXPM_GEOIP_COUNTRY_PATH=priv/geoip/country.mmdb
```

`HEXPM_GEOIP_COUNTRY_PATH` overrides the bundled file. To update the database, run the task again and restart, or call `Geolix.reload_databases/0`.

If no database is found, the app starts and the pages leave out locations.
