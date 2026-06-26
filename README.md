# IPUMS White Male Privilege Pipeline

This workspace contains the Julia replication pipeline for the intersectional
wage decomposition and Gini counterfactual results.

## Replicate the Findings

Use the top-level entry point:

```powershell
julia --project=. run_ipums_white_male_privilege_pipeline.jl
```

The script reads the IPUMS API key from `IPUMS_API_KEY`, unless `--api-key` is
provided. It downloads or reuses the extract, builds analysis tables, and writes
figures to `ipums_white_male_privilege_pipeline_results_julia`.

Common variants:

```powershell
# Force a fresh IPUMS API retrieval, then analyze
julia --project=. run_ipums_white_male_privilege_pipeline.jl --retrieve-data --api-key YOUR_KEY

# Force a fresh IPUMS API retrieval and stop after writing the CSV
julia --project=. run_ipums_white_male_privilege_pipeline.jl --retrieve-data --download-only --api-key YOUR_KEY

# Analyze an existing CSV without using the IPUMS API
julia --project=. run_ipums_white_male_privilege_pipeline.jl --analyze-only

# Rebuild figures from existing result tables
julia --project=. run_ipums_white_male_privilege_pipeline.jl --figures-only

# Fast local check with fewer bootstrap replicates
julia --project=. run_ipums_white_male_privilege_pipeline.jl --analyze-only --bootstrap-reps 20
```

## Workspace Layout

- `run_ipums_white_male_privilege_pipeline.jl`: single user-facing replication file.
- `src/WhiteMalePrivilegePipeline.jl`: module wrapper and include order.
- `src/Config.jl`: defaults, variables, command-line options.
- `src/IpumsExtract.jl`: IPUMS API extract submission and download.
- `src/DataPrep.jl` and `src/InputSample.jl`: data normalization and sample construction.
- `src/WeightedStats.jl`, `src/Adjustment.jl`, and `src/Decomposition.jl`: statistical core.
- `src/Tables.jl`, `src/Figures.jl`, and `src/Pipeline.jl`: output tables, figures, and orchestration.
- `ipums_white_male_privilege_extract_julia/`: downloaded and processed extract files.
- `ipums_white_male_privilege_pipeline_results_julia/`: generated tables, figures, and diagnostics.
