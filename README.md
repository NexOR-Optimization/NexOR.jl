# NexOR.jl

Solve JuMP models through the public API at `https://api.nexoropt.com`.
Executions, results, accounts, API keys, credits and problem records share this
API root. Create a Solve API key on the [NexOR API Keys page](https://www.nexoropt.com/my/solve/keys)
and set `NEXOR_API_KEY` before running the example.

```julia
using JuMP
import NexOR

# NEXOR_API_KEY contains the Solve API key created in the customer portal.
model = Model(NexOR.Optimizer)
set_attribute(model, "solver", "HiGHS")
set_time_limit_sec(model, 120)
@variable(model, 0 <= x <= 4)
@variable(model, 0 <= y <= 3)
@constraint(model, x + y <= 5)
@objective(model, Max, 2x + y)
optimize!(model)
solution_summary(model)
```

The default API URL is `https://api.nexoropt.com`.
`NEXOR_SERVER_URL` or the `server_url` optimizer attribute can override it.
The `api_key` attribute can override `NEXOR_API_KEY`.

The optimizer supports incremental model construction, including
`direct_model(NexOR.Optimizer())`. Adding or editing variables, constraints and
objectives updates the local MOF model; only `optimize!` submits it to the
server. Edits invalidate the previous solution, and each subsequent solve
submits the updated model.

## Solve locally using MathOptFormat

Use NexOR to build a JuMP model, solve its MathOptFormat file with HiGHS, and
load the solution back into the original model. All steps run locally.

```julia
using JuMP
import HiGHS
import MathOptInterface as MOI
import NexOR

model = direct_model(NexOR.Optimizer())
@variable(model, 0 <= x <= 4)
@variable(model, 0 <= y <= 3)
@constraint(model, x + y <= 5)
@objective(model, Max, 2x + y)
write_to_file(model, "problem.mof.json")

# Read the file, copy its model to HiGHS, and solve.
mof = MOI.FileFormats.MOF.Model()
MOI.read_from_file(mof, "problem.mof.json")
solver = MOI.instantiate(HiGHS.Optimizer; with_bridge_type = Float64)
index_map = MOI.copy_to(solver, mof)
MOI.optimize!(solver)
NexOR.write_solution("solution.json", solver, mof, index_map)

# Load the saved result and query the original JuMP model and variables.
NexOR.load_solution!(backend(model), "solution.json")
termination_status(model)  # OPTIMAL
objective_value(model)     # 9.0
value(x)                   # 4.0
value(y)                   # 1.0
```

Keep the original model unchanged between writing the problem and loading the
solution. NexOR matches primal values by variable order in the MathOptFormat
file. The solution JSON stores statuses, available objective values, and
variable primals for the first result.

## Development

See the [contributor guide](CONTRIBUTING.md) for testing and deployment details.
