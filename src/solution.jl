#  Copyright (c) 2026: NexOR Optimization SRL
#
#  Use of this source code is governed by an MIT-style license that can be found
#  in the LICENSE.md file or at https://opensource.org/licenses/MIT.

# The solution wire format: the MOI solution attributes of the remote solve,
# by name, plus the primal value of each variable in the order of the
# variables of the MathOptFormat file. The client loads them into the
# `MOI.Utilities.MockOptimizer` of `NexOR.Optimizer`, so every solution
# query is answered locally by MOI itself — no getters to implement on
# either side. Attributes `MockOptimizer` cannot store yet (`SolveTimeSec`,
# ...) are simply not supported; `RawStatusString` is the one exception,
# carried outside the mock because `JuMP.solution_summary` requires it
# unconditionally.

const _SOLUTION_ATTRIBUTES = Dict{String,MOI.AbstractModelAttribute}(
    "termination_status" => MOI.TerminationStatus(),
    "primal_status" => MOI.PrimalStatus(),
    "dual_status" => MOI.DualStatus(),
    "result_count" => MOI.ResultCount(),
    "objective_value" => MOI.ObjectiveValue(),
    "dual_objective_value" => MOI.DualObjectiveValue(),
    "raw_status" => MOI.RawStatusString(),
)

"""
    write_solution(filename, optimizer::MOI.ModelLike, mof::MOF.Model, index_map)

Write the first result of a solved optimizer to a NexOR solution JSON file.
Pass the MathOptFormat model read from disk and the index map returned by
`MOI.copy_to(optimizer, mof)` so primal values follow the file's variable order.
The file stores statuses, available objective values, and variable primals.
"""
function write_solution(
    filename::AbstractString,
    optimizer::MOI.ModelLike,
    mof::MOI.FileFormats.MOF.Model,
    index_map::MOI.Utilities.IndexMap,
)
    attributes = Dict{String,Any}()
    for (name, attr) in _SOLUTION_ATTRIBUTES
        value = try
            MOI.get(optimizer, attr)
        catch err
            optional =
                attr isa
                Union{MOI.ObjectiveValue,MOI.DualObjectiveValue,MOI.RawStatusString}
            if !optional || err isa InterruptException
                rethrow()
            end
            continue # The solver may not provide this attribute.
        end
        if value isa AbstractFloat && !isfinite(value)
            continue # JSON has no Inf/NaN.
        end
        attributes[name] = value isa Enum ? string(value) : value
    end
    attributes["result_count"] = min(attributes["result_count"], 1)
    primal = if MOI.get(optimizer, MOI.PrimalStatus()) == MOI.NO_SOLUTION
        nothing
    else
        [
            MOI.get(optimizer, MOI.VariablePrimal(), index_map[vi]) for
            vi in MOI.get(mof, MOI.ListOfVariableIndices())
        ]
    end
    write(filename, JSON.json((; attributes, primal)))
    return
end

# A loop instead of a predicate closure, so that juliac can trim the lookup.
function _status(::Type{E}, name::String) where {E}
    for status in instances(E)
        if string(status) == name
            return status
        end
    end
    throw(ArgumentError("unknown status: $name"))
end

_lift(::MOI.TerminationStatus, value) = _status(MOI.TerminationStatusCode, value)

function _lift(::Union{MOI.PrimalStatus,MOI.DualStatus}, value)
    return _status(MOI.ResultStatusCode, value)
end

_lift(::MOI.ResultCount, value) = Int(value)

_lift(::Union{MOI.ObjectiveValue,MOI.DualObjectiveValue}, value) = Float64(value)

"""
    load_solution!(mock::MOI.Utilities.MockOptimizer, solution)

Load the `{"attributes": ..., "primal": ...}` solution of the wire into
`mock` so MOI can answer solution queries locally.
"""
function load_solution!(mock::MOI.Utilities.MockOptimizer, solution)
    variables = MOI.get(mock, MOI.ListOfVariableIndices())
    primal = solution["primal"]
    if primal !== nothing
        if length(primal) != length(variables)
            throw(DimensionMismatch("solution primal length does not match the model"))
        end
        primal = Float64.(primal)
    end
    encoded_attributes = solution["attributes"]
    for name in ("termination_status", "result_count")
        if !haskey(encoded_attributes, name)
            throw(ArgumentError("solution is missing `$name`"))
        end
    end
    attributes = Pair{MOI.AbstractModelAttribute,Any}[]
    for (name, value) in encoded_attributes
        if name == "raw_status" # not storable in the mock, kept by the caller
            continue
        end
        attr = _SOLUTION_ATTRIBUTES[String(name)]
        push!(attributes, attr => _lift(attr, value))
    end
    # Optional fields omitted by this solve must not retain previous values.
    empty!(mock.objective_value)
    empty!(mock.dual_objective_value)
    empty!(mock.primal_status)
    empty!(mock.dual_status)
    empty!(mock.variable_primal)
    for (attr, value) in attributes
        MOI.set(mock, attr, value)
    end
    if primal !== nothing
        for (vi, value) in zip(variables, primal)
            MOI.set(mock, MOI.VariablePrimal(), vi, value)
        end
    end
    return
end
