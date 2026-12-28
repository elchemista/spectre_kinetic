defmodule SpectreKinetic.StackContractAgent do
  @moduledoc false

  use Spectre.Agent,
    stack: SpectreKinetic.StackContractStack,
    prompt_root: "test/fixtures/prompts"
end

defmodule SpectreKinetic.StackContractTest do
  use ExUnit.Case, async: true

  alias Spectre.Action.Provider
  alias Spectre.Stack.Contract.V1
  alias Spectre.Stack.Definition
  alias Spectre.Stack.Runtime
  alias SpectreKinetic.Classifiers.PlanConfidence
  alias SpectreKinetic.Classifiers.SafetyRisk
  alias SpectreKinetic.StackContractActions
  alias SpectreKinetic.StackContractAgent
  alias SpectreKinetic.StackContractStack

  test "publishes the versioned decision-interpreter manifest" do
    assert SpectreKinetic.version() == "0.2.2"
    assert {:ok, package} = V1.verify_installable(Spectre.Kinetic)
    assert package.id == :kinetic
    assert package.version == "0.2.2"
    assert package.spectre == "~> 0.5.0"
    assert Version.match?(Spectre.version(), package.spectre)
    assert package.provides == [{:service, :kinetic}]
    assert package.operations == []
    assert package.actions == []
    assert package.resources == []
    assert package.agent_extensions == [Spectre.Kinetic.Extension]
    assert package.metadata == %{role: :decision_interpreter}
  end

  test "selecting the Stack installs the Kinetic planner and classifier pipeline" do
    assert {:ok, config} = Spectre.Kinetic.config(StackContractAgent)

    assert config[:mode] == :closed_moves

    assert config[:classifiers] == [
             {PlanConfidence, [fallback: :heuristic]},
             {SafetyRisk, [fallback: :heuristic, threshold: 0.85, outcome: :reject]}
           ]

    assert {Spectre.Kinetic.Planner, planner_opts} =
             Spectre.ActionConfig.planner(StackContractAgent)

    assert planner_opts[:classifiers] == config[:classifiers]

    assert Spectre.Stack.service(StackContractAgent, Spectre.Action.Planner) ==
             {Spectre.Kinetic.Planner, planner_opts}

    assert StackContractAgent.__spectre_definition__().config[:kinetic] == config

    assert {:ok, provider} =
             Spectre.ActionConfig.provider(StackContractAgent, :kinetic)

    assert provider.module == Spectre.Kinetic.Actions
    assert {:ok, [spec]} = Provider.actions(provider, :all)
    assert spec.name == :ping
    assert spec.mode == :read
  end

  test "compiles classifiers and provider selection into immutable Stack data" do
    assert {:ok, installation} =
             Definition.installation(StackContractStack, :kinetic)

    assert installation.config == %{
             options: [
               mode: :closed_moves,
               actions: StackContractActions,
               modes: [ping: :read]
             ],
             classifiers: [
               %{module: PlanConfidence, options: [fallback: :heuristic]},
               %{
                 module: SafetyRisk,
                 options: [fallback: :heuristic, threshold: 0.85, outcome: :reject]
               }
             ]
           }

    assert {:ok, reference} =
             Definition.resolve(StackContractStack, :service, :kinetic)

    assert reference.package == :kinetic
  end

  test "does not invent a global Stack runtime" do
    assert {:ok, []} = Runtime.child_specs(StackContractStack)
  end
end
