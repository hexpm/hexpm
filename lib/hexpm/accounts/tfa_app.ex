defmodule Hexpm.Accounts.TFAApp do
  use Hexpm.Schema

  @derive {JSON.Encoder, only: []}

  embedded_schema do
    field :name, :string
    field :secret, :string
    field :inserted_at, :utc_datetime_usec
  end

  def build(name, secret) do
    %__MODULE__{}
    |> cast(%{name: name}, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required(:name)
    |> validate_length(:name, max: 64)
    |> validate_format(:name, ~r/\A\P{C}+\z/u, message: "can't contain control characters")
    |> put_change(:id, Ecto.UUID.generate())
    |> put_change(:secret, secret)
    |> put_change(:inserted_at, DateTime.utc_now())
    |> apply_action(:insert)
  end
end
