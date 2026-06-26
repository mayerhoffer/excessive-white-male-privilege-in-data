const API_KEY_ENVVAR = "IPUMS_API_KEY"

const DEFAULT_SAMPLES = vcat(
    ["us1940a", "us1950a", "us1960a", "us1970a", "us1980a", "us1990a", "us2000a"],
    ["us$(year)a" for year in 2001:2024],
)

const VARIABLES = [
    "YEAR", "SAMPLE", "SERIAL", "PERNUM", "PERWT",
    "AGE", "SEX", "RACE", "RACED", "HISPAN", "HISPAND",
    "EMPSTAT", "EMPSTATD", "UHRSWORK", "WKSWORK2",
    "INCWAGE", "INCTOT", "INCEARN",
    "EDUC", "EDUCD", "STATEFIP", "METRO", "OCC", "IND",
    "CLASSWKR", "CLASSWKRD",
    "BPL", "BPLD", "CITIZEN", "YRIMMIG",
]

const RAW_WAGE_VAR = "WEEKLY_WAGE_APPROX"
const PRICE_BASIS_NOTE = "Matches the Python code: INCWAGE is converted to nominal weekly wages; no CPI deflator is applied."
const MIN_AGE = 25.0
const MAX_AGE = 64.0
const REQUIRE_EMPLOYED = true
const FULL_TIME_FULL_YEAR = true
const MIN_USUAL_HOURS = 35.0
const MIN_WKSWORK2_CODE = 5.0

const P_GRID = collect(round.(0.10:0.05:0.90, digits=2))
const BASELINE_N_BINS = 20
const SENSITIVITY_BINS = [1, 5, 10, 20, 50, 100]

const MIN_UNWEIGHTED_CELL_N = 50
const MIN_WEIGHTED_CELL_N = 5_000.0
const CI_LO = 0.025
const CI_HI = 0.975

const ALL_GROUPS = [
    "White men", "White women",
    "Black men", "Black women",
    "Hispanic men", "Hispanic women",
]

const BRANCHES = Dict(
    "Black" => Dict("men" => "Black men", "women" => "Black women", "label" => "Black/White"),
    "Hispanic" => Dict("men" => "Hispanic men", "women" => "Hispanic women", "label" => "Hispanic/White"),
)

const CONTROL_CONTINUOUS = ["AGE", "AGE2", "UHRSWORK"]
const CONTROL_CATEGORICAL = ["EDUC", "STATEFIP", "METRO", "OCC_COARSE", "IND_COARSE"]
const OCC_DIVISOR = 100.0
const IND_DIVISOR = 100.0

Base.@kwdef mutable struct Options
    api_key::Union{Nothing,String} = nothing
    samples::Vector{String} = copy(DEFAULT_SAMPLES)
    extract_dir::String = "ipums_white_male_privilege_extract_julia"
    data_csv::String = "ipums_white_male_privilege_extract_julia/ipums_white_male_privilege_long_series.csv"
    out_dir::String = "ipums_white_male_privilege_pipeline_results_julia"
    download_only::Bool = false
    analyze_only::Bool = false
    figures_only::Bool = false
    force_download::Bool = false
    retrieve_data::Bool = false
    bootstrap_reps::Int = 200
    seed::Int = 20260614
    poll_seconds::Int = 60
end

function parse_args(argv)::Options
    opts = Options()
    i = 1
    while i <= length(argv)
        a = argv[i]
        if a == "--api-key"
            i += 1; opts.api_key = argv[i]
        elseif a == "--samples"
            i += 1; opts.samples = [strip(s) for s in split(argv[i], ",") if !isempty(strip(s))]
        elseif a == "--extract-dir"
            i += 1; opts.extract_dir = argv[i]
        elseif a == "--data-csv"
            i += 1; opts.data_csv = argv[i]
        elseif a == "--out-dir"
            i += 1; opts.out_dir = argv[i]
        elseif a == "--download-only"
            opts.download_only = true
        elseif a == "--analyze-only"
            opts.analyze_only = true
        elseif a == "--figures-only"
            opts.figures_only = true
        elseif a == "--retrieve-data" || a == "--download-from-ipums"
            opts.retrieve_data = true
            opts.force_download = true
        elseif a == "--force-download"
            opts.force_download = true
        elseif a == "--bootstrap-reps"
            i += 1; opts.bootstrap_reps = parse(Int, argv[i])
        elseif a == "--seed"
            i += 1; opts.seed = parse(Int, argv[i])
        elseif a == "--poll-seconds"
            i += 1; opts.poll_seconds = parse(Int, argv[i])
        elseif a == "--help" || a == "-h"
            print_help(); exit(0)
        else
            error("Unknown argument: $a")
        end
        i += 1
    end
    return opts
end

function print_help()
    println("""
    Julia IPUMS USA excessive White male privilege pipeline

    Usage:
      julia --project=. run_ipums_white_male_privilege_pipeline.jl [options]

    Key options:
      --api-key KEY              IPUMS API key; otherwise reads IPUMS_API_KEY
      --samples ids              Comma-separated IPUMS USA sample IDs
      --download-only            Submit/download/build CSV only
      --retrieve-data            Force a fresh IPUMS API retrieval, then analyze
      --download-from-ipums      Alias for --retrieve-data
      --analyze-only             Analyze existing --data-csv
      --figures-only             Build figures from existing result tables only
      --force-download           Submit a new IPUMS extract
      --bootstrap-reps N         Default 200; use 20 for a fast check

    Broader Julia default samples:
      $(join(DEFAULT_SAMPLES, ", "))
    """)
end
