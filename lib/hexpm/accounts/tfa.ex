defmodule Hexpm.Accounts.TFA do
  use Hexpm.Schema

  @primary_key false
  embedded_schema do
    embeds_many :apps, Hexpm.Accounts.TFAApp, on_replace: :delete
    embeds_many :recovery_codes, Hexpm.Accounts.RecoveryCode
  end

  @max_apps 5

  # As recommended by requirement R6 in Section 4 of RFC 4226
  # https://www.rfc-editor.org/rfc/rfc4226.html#section-4
  @secret_security_bits 160

  def changeset(tfa, params) do
    tfa
    |> cast(params, [])
    |> cast_embed(:recovery_codes)
  end

  def max_apps(), do: @max_apps

  def generate_secret() do
    @secret_security_bits
    |> div(8)
    |> :crypto.strong_rand_bytes()
    |> Base.encode32()
  end

  # addwindow 1 creates a token 30 seconds ahead
  def time_based_token(secret) do
    :pot.totp(secret, addwindow: 1)
  end

  # Check a token 30 seconds ahead and within a margin of error of 2 time windows (60 seconds)
  def token_valid?(secret, token) when is_binary(secret) do
    :pot.valid_totp(token, secret, window: 2, addwindow: 1)
  end

  def token_valid?(%__MODULE__{apps: apps}, token) do
    Enum.any?(apps, &token_valid?(&1.secret, token))
  end
end
