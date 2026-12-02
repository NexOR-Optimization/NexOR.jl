#  Copyright (c) 2026: NexOR Optimization SRL
#
#  Use of this source code is governed by an MIT-style license that can be found
#  in the LICENSE.md file or at https://opensource.org/licenses/MIT.

module IncrementalTests

using Test
using JuMP
import HiGHS
import JSON
import NexOR
import MathOptInterface as MOI

@testset "incremental MOI interface" begin
    client = NexOR.Optimizer()
    @test MOI.supports_incremental_interface(client)
    @test MOI.get(client, MOI.ResultCount()) == 0
    MOI.Test.runtests(
        client,
        MOI.Test.Config(exclude = Any[MOI.optimize!]);
        include = [
            "test_model_Name_VariableName_ConstraintName",
            "test_model_is_valid",
            "test_model_delete",
            "test_modification_",
            "test_basic_ScalarAffineFunction_LessThan",
            "test_basic_VectorAffineFunction_Nonnegatives",
        ],
    )
end

@testset "direct JuMP construction, edits and serialization" begin
    client = NexOR.Optimizer()
    model = direct_model(client)
    set_attribute(model, "solver", "HiGHS")
    @test backend(model) === client
    @variable(model, 0 <= x <= 4, start = 1)
    @variable(model, y >= 0)
    @constraint(model, row, x + y <= 5)
    @objective(model, Max, 2x + y)
    @test variable_by_name(model, "x") == x
    @test constraint_by_name(model, "row") == row
    @test start_value(x) == 1
    set_start_value(x, 2)
    @test start_value(x) == 2
    set_upper_bound(x, 3)
    set_normalized_coefficient(row, y, 2)
    set_normalized_rhs(row, 6)
    set_objective_coefficient(model, x, 3)
    @test upper_bound(x) == 3
    @test normalized_coefficient(row, y) == 2
    @test normalized_rhs(row) == 6
    @test coefficient(objective_function(model), x) == 3

    # Store a solution, then exercise every edit path without an HTTP server.
    function solved!()
        client.problem_id = "prb_test"
        client.raw_status = "optimal"
        MOI.set(client.model, MOI.TerminationStatus(), MOI.OPTIMAL)
        MOI.set(client.model, MOI.ResultCount(), 1)
        return
    end
    function invalidated()
        @test client.problem_id === nothing
        @test MOI.get(client, MOI.TerminationStatus()) == MOI.OPTIMIZE_NOT_CALLED
        @test MOI.get(client, MOI.ResultCount()) == 0
        @test MOI.get(client, MOI.RawStatusString()) == "optimize not called"
        return
    end
    edits = (
        () -> @variable(model, z),
        () -> @constraint(model, x + y >= 1),
        () -> set_objective_sense(model, MOI.MIN_SENSE),
        () -> set_start_value(x, 3),
        () -> set_upper_bound(x, 2),
        () -> set_normalized_coefficient(row, y, 3),
        () -> set_objective_coefficient(model, x, 4),
        () -> delete(model, row),
    )
    for edit in edits
        solved!()
        edit()
        invalidated()
    end
    @test !is_valid(model, row)
    @test is_valid(model, x)
    @test length(NexOR._problem(client)["variables"]) == 3
    solved!()
    source = MOI.Utilities.Model{Float64}()
    source_x = MOI.add_variable(source)
    map = MOI.copy_to(client, source)
    @test MOI.is_valid(client, map[source_x])
    @test MOI.get(client, MOI.NumberOfVariables()) == 1
    invalidated()
    solved!()
    MOI.empty!(client)
    @test MOI.is_empty(client)
    invalidated()
end

@testset "local MathOptFormat solution round trip" begin
    model = direct_model(NexOR.Optimizer())
    @variable(model, unused)
    @variable(model, 0 <= x <= 4)
    @variable(model, 0 <= y <= 3)
    delete(model, unused)
    @constraint(model, x + y <= 5)
    @objective(model, Max, 2x + y)

    mktempdir() do dir
        problem_file = joinpath(dir, "problem.mof.json")
        solution_file = joinpath(dir, "solution.json")
        write_to_file(model, problem_file)
        mof = MOI.FileFormats.MOF.Model()
        MOI.read_from_file(mof, problem_file)
        solver = MOI.instantiate(HiGHS.Optimizer; with_bridge_type = Float64)
        MOI.set(solver, MOI.Silent(), true)
        index_map = MOI.copy_to(solver, mof)
        MOI.optimize!(solver)
        NexOR.write_solution(solution_file, solver, mof, index_map)
        NexOR.load_solution!(backend(model), solution_file)

        @test termination_status(model) == MOI.OPTIMAL
        @test result_count(model) == 1
        @test raw_status(model) == MOI.get(solver, MOI.RawStatusString())
        @test objective_value(model) ≈ 9.0
        @test value(x) ≈ 4.0
        @test value(y) ≈ 1.0

        mismatched = direct_model(NexOR.Optimizer())
        @variable(mismatched, z)
        @test_throws DimensionMismatch NexOR.load_solution!(
            backend(mismatched),
            solution_file,
        )
        @test termination_status(mismatched) == MOI.OPTIMIZE_NOT_CALLED

        @constraint(model, x >= 5)
        @test termination_status(model) == MOI.OPTIMIZE_NOT_CALLED
        @test result_count(model) == 0

        write_to_file(model, problem_file)
        MOI.empty!(mof)
        MOI.read_from_file(mof, problem_file)
        index_map = MOI.copy_to(solver, mof)
        MOI.optimize!(solver)
        NexOR.write_solution(solution_file, solver, mof, index_map)
        @test JSON.parsefile(solution_file)["primal"] === nothing
        NexOR.load_solution!(backend(model), solution_file)
        @test termination_status(model) == MOI.INFEASIBLE
        @test primal_status(model) == MOI.NO_SOLUTION
    end
end

end # module IncrementalTests
