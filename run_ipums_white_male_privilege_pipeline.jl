#!/usr/bin/env julia

# Single replication entry point.
#
# Usage:
#   julia --project=. run_ipums_white_male_privilege_pipeline.jl [options]
#
# Common examples:
#   julia --project=. run_ipums_white_male_privilege_pipeline.jl --retrieve-data --api-key YOUR_KEY
#   julia --project=. run_ipums_white_male_privilege_pipeline.jl --retrieve-data --download-only
#   julia --project=. run_ipums_white_male_privilege_pipeline.jl --analyze-only --bootstrap-reps 20
#   julia --project=. run_ipums_white_male_privilege_pipeline.jl --figures-only

include(joinpath(@__DIR__, "src", "WhiteMalePrivilegePipeline.jl"))

using .WhiteMalePrivilegePipeline

if abspath(PROGRAM_FILE) == @__FILE__
    WhiteMalePrivilegePipeline.main()
end
