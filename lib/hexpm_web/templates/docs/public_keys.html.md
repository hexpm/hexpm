## Public keys

This page lists the public keys used by Hex.pm. Hex uses those public keys to guarantee developers can safely fetch the registry hosted by Hex.pm.

If you have been linked to this page from an error message, your Hex client couldn't verify the registry with the keys it has. Below you can find the up to date keys and instructions on how to install them for your client.

**Remember to only install public keys from sources you trust!**

### Hex.pm public keys

#### Root keys

Hex 2.8.0 and later verify the registry with three root keys. Each one was generated on its own hardware security key and can't be copied off it. The root keys sign a list of intermediate keys, an intermediate key signs a list of signing keys, and a signing key signs the registry files. Hex fetches both lists from the repository and requires two of the root keys to have signed the first one.

* **Public keys released:** 03/Dec/2026
* **Last changed:** never

In Hex 2.8.0 and later, `mix hex.repo list` shows the fingerprints of the root keys of the `hexpm` repository.

Fingerprint: `SHA256:LItKI0m9M7l66RE0m7OqI6tbfe2WgDSatLLa0/mKiaw`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEnlCjUIrDO5cr8pFCWnWKpCRZisCheOTn
t62BsIIsE5TOoP9jcwJ1wmGOEaXN28gbhamkBoItm0APbxkRbcdgTxZdtbFkvOAF
/vq9dmxjPja7cz64AVjQn0dXuObgIMLi
-----END PUBLIC KEY-----
```

Fingerprint: `SHA256:g/SC5k7tzkr+wOevYZrgQ5H+tGz4ffEYrHWFVtkI/og`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE4dKUMP5hteBmf4XrZi8ELqDiLkO38ww5
UOPoig+LvpHBXnDgVG7fOMWmgP7FFJaV7dOxCYdEGrVRhZYybVpZCfhUzpfIcJPs
cZ1e9DG67fltCDpSzUU1PPx5+5bI9cf3
-----END PUBLIC KEY-----
```

Fingerprint: `SHA256:wQdXHbOsNW3tykbl/cuIrMe5YDuWMN66zQ+Mdk7bBuI`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE+J4+nS1KQoGW2+Y7/ZaHpqbKPAfHZNp2
FXg7GTEzrvGgP7eo0NM9MEv5yxD2IsAPw9Rtz+URpS2GZcXMg6ETIr01MfZkTX4j
CbRfoN0A1dYcYoroPyj4rIi/PV2+2HxW
-----END PUBLIC KEY-----
```

#### Registry key of earlier clients

Hex 2.7 and earlier, and other clients without root key support, verify the registry with this RSA key. The registry files carry its signature next to the signature of a signing key.

<!-- NOTE: When adding new public key, remember to update https://repo.hex.pm/public_key -->

* **Public key released:** 03/Mar/2016
* **Last changed:** never

```nohighlight
-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEApqREcFDt5vV21JVe2QNB
Edvzk6w36aNFhVGWN5toNJRjRJ6m4hIuG4KaXtDWVLjnvct6MYMfqhC79HAGwyF+
IqR6Q6a5bbFSsImgBJwz1oadoVKD6ZNetAuCIK84cjMrEFRkELtEIPNHblCzUkkM
3rS9+DPlnfG8hBvGi6tvQIuZmXGCxF/73hU0/MyGhbmEjIKRtG6b0sJYKelRLTPW
XgK7s5pESgiwf2YC/2MGDXjAJfpfCd0RpLdvd4eRiXtVlE9qO9bND94E7PgQ/xqZ
J1i2xWFndWa6nfFnRxZmCStCOZWYYPlaxr+FZceFbpMwzTNs4g3d4tLNUcbKAIH4
0wIDAQAB
-----END PUBLIC KEY-----
```

#### Revoked keys

No public keys have been revoked yet.

### Installation instructions

#### Mix

Upgrade Hex with `mix local.hex`. A new Hex release has the current keys.

Run [`mix help hex.repo`](https://hexdocs.pm/hex/Mix.Tasks.Hex.Repo.html) in your terminal for instructions on setting keys by hand.
