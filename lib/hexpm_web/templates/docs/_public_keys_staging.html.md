#### Root keys

Hex 2.8.0 and later verify the registry with three root keys. Each one was generated on its own hardware security key and can't be copied off it. The root keys sign a list of intermediate keys, an intermediate key signs a list of signing keys, and a signing key signs the registry files. Hex fetches both lists from the repository and requires two of the root keys to have signed the first one.

In Hex 2.8.0 and later, `mix hex.repo list` shows the fingerprints of the root keys of the `hexpm` repository.

Fingerprint: `SHA256:XzmBWqWGqoj1KiCgm9OtmqdTaGHXX+mN+hFu102RnDM`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEN0abHqkAl2ovmmPfsVVKM5OlYzUQBxO5
KM2SsrWfxM4F5ryFsnURcS7bLw0xbb+tCgGmBi3kXtkrz46H+kvNZeLkezxx5e8X
bgYe7Uf4ti9CQtHsy505xVL/rEjIvBq0
-----END PUBLIC KEY-----
```

Fingerprint: `SHA256:6Bzo4IxjSnMudRETwBWh/7q8Uv6WQtfYdTVN7dapuX8`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAErhhgiJZJWe4VCgIWTwBjrYlReCtf0Xi+
+CP1vWvi8iuQ6vbSPosJ7RVmq53sCbAtOV4QrgIyi1ufWHIj1sPz+eWV+oP60Ut5
0YqUU+gTXRnGqZKU6BPTKjso4KV2sOgp
-----END PUBLIC KEY-----
```

Fingerprint: `SHA256:BuiKGhNBhV0l++5cgCseLV2zx81ElkdJS0wO7g1/fiU`

```nohighlight
-----BEGIN PUBLIC KEY-----
MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAES5MCUHaCoFsIyMWNB0cUi7LdveZZRKQL
wkG33aI30gl1FkeDzTRkFobunKKGJLiSf/w56jR/eBxwLDLE7GsOyFVq2cQDD6L2
L/nGB3uPwQyL8HcQk446MDgul6tlq+Jp
-----END PUBLIC KEY-----
```

#### Registry key of earlier clients

Hex 2.7 and earlier, and other clients without root key support, verify the registry with this RSA key. The registry files carry its signature next to the signature of a signing key.

```nohighlight
-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA56Ac/wvs6VjHOC48BNFO
WPrxrogxKEvD3DeYWEbJaPvRLtlan9mw5fIjlA5zHsmwyWfItQmOWxayWD1rHPjP
FW7WHs7h3ceSI6g3sIgsUp5Tw1x1gedPm5n+pkPovfhLGADpi+WmkHLLIIAQUrmP
7mlRgnfkdizGuqTbG7qmRoGmAXqEiZMNBsm8TtfIsBPUjnZcHizwMdytSkwqfQsP
K0kbtVsGPpdRKdkf+uMfIG+mJPKrIc0YZdhfAiD2kwmzoij2K01l7TrI/U5g1Yb7
6O9nw0Y47KB6o9Hzwfkk/KUVPn0hrcGmkbAOKe03PxYTlyrockvEP9Hu6ncGvyby
FQIDAQAB
-----END PUBLIC KEY-----
```

#### Revoked keys

No public keys have been revoked yet.
