defmodule Instantflow.Identity.Department do
  use Ecto.Schema
  import Ecto.Changeset

  schema "departments" do
    field :name, :string
    belongs_to :organization, Instantflow.Identity.Organization
    timestamps(type: :utc_datetime)
  end

  def changeset(department, attrs) do
    department
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name], message: "é obrigatório")
    |> validate_length(:name, max: 120, message: "deve ter no máximo 120 caracteres")
    |> unique_constraint(:name,
      name: :departments_organization_id_name_index,
      message: "já existe nesta organização"
    )
  end
end
