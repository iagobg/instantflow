defmodule Instantflow.Access.Role do
  @moduledoc "An organization-owned workflow identity with optional platform permissions."
  use Ecto.Schema
  import Ecto.Changeset

  @permission_options [
    {"Consultar saldos do departamento", "finance_view"},
    {"Reservar orçamento do departamento", "finance"},
    {"Alocar orçamento do departamento", "finance_allocator"},
    {"Estornar despesas do departamento", "finance_reverser"},
    {"Cadastrar cálculos Python", "python_author"},
    {"Revisar e ativar cálculos Python", "python_reviewer"},
    {"Vincular cálculos Python a fluxos", "python_binder"},
    {"Executar cálculos Python", "python_execute"},
    {"Consultar código de cálculos Python", "python_source"}
  ]
  @permissions Enum.map(@permission_options, &elem(&1, 1))

  schema "organization_roles" do
    belongs_to :organization, Instantflow.Identity.Organization
    field :key, :string
    field :name, :string
    field :permissions, {:array, :string}, default: []
    field :revision, :integer, default: 1
    timestamps(type: :utc_datetime)
  end

  def permission_options, do: @permission_options

  def changeset(role, attrs) do
    role
    |> cast(attrs, [:name, :permissions], message: fn _, _ -> "valor inválido" end)
    |> update_change(:name, &String.trim(&1 || ""))
    |> validate_required([:name, :permissions], message: "é obrigatório")
    |> validate_length(:name, max: 120, message: "use no máximo 120 caracteres")
    |> validate_subset(:permissions, @permissions, message: "contém uma função desconhecida")
    |> update_change(:permissions, &Enum.sort(Enum.uniq(&1)))
    |> unique_constraint(:name,
      name: :organization_roles_unique_name,
      message: "já existe nesta organização"
    )
  end
end
