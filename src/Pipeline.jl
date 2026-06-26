function build_ci_tables_from_replicates(tab_dir::String)
    q_files = sort(filter(f -> occursin(r"^quantile_replicates_\d+\.csv$", basename(f)), readdir(tab_dir; join=true)))
    s_files = sort(filter(f -> occursin(r"^summary_replicates_\d+\.csv$", basename(f)), readdir(tab_dir; join=true)))
    g_files = sort(filter(f -> occursin(r"^gini_replicates_\d+\.csv$", basename(f)), readdir(tab_dir; join=true)))
    isempty(q_files) && error("No quantile replicate CSVs found in $tab_dir")
    isempty(s_files) && error("No summary replicate CSVs found in $tab_dir")
    isempty(g_files) && error("No gini replicate CSVs found in $tab_dir")
    qrep = vcat([CSV.read(f, DataFrame) for f in q_files]...)
    srep = vcat([CSV.read(f, DataFrame) for f in s_files]...)
    grep = vcat([CSV.read(f, DataFrame) for f in g_files]...)
    qci = ci_table(qrep, [:YEAR, :wage_mode, :branch, :branch_label, :p],
        [:R, :g_i, :g_p, :WM0, :WM_gap_dollars, :WM_gap_share, :Y_WM, :Y_WW, :Y_MM, :Y_MW])
    sci = ci_table(srep, [:YEAR, :wage_mode, :branch, :branch_label],
        [:mean_g_p, :mean_g_i, :mean_R, :mean_WM_gap_dollars, :avg_g_p, :avg_g_i, :avg_R, :avg_WM_gap_dollars, :upper_tail_avg_g_p])
    gci = ci_table(grep, [:YEAR, :wage_mode, :branch, :branch_label, :counterfactual, :N_BINS],
        [:gini_actual, :gini_cf, :delta_gini, :percent_gini_reduction, :removed_mass_weighted, :transfer_per_non_wm_worker])
    CSV.write(joinpath(tab_dir, "quantile_estimates_with_bootstrap_ci.csv"), qci)
    CSV.write(joinpath(tab_dir, "summary_estimates_with_bootstrap_ci.csv"), sci)
    CSV.write(joinpath(tab_dir, "gini_estimates_with_bootstrap_ci.csv"), gci)
    return qci, sci, gci
end

function run_figures_only(out_dir::String)
    tab_dir = joinpath(out_dir, "tables")
    fig_dir = joinpath(out_dir, "figures")
    ensure_dir(fig_dir)
    qci_path = joinpath(tab_dir, "quantile_estimates_with_bootstrap_ci.csv")
    sci_path = joinpath(tab_dir, "summary_estimates_with_bootstrap_ci.csv")
    gci_path = joinpath(tab_dir, "gini_estimates_with_bootstrap_ci.csv")
    if all(isfile, [qci_path, sci_path, gci_path])
        qci = CSV.read(qci_path, DataFrame)
        sci = CSV.read(sci_path, DataFrame)
        gci = CSV.read(gci_path, DataFrame)
    else
        qci, sci, gci = build_ci_tables_from_replicates(tab_dir)
    end
    make_figures(qci, sci, gci, fig_dir)
    @info "Figures written" fig_dir=fig_dir
end

function write_group_counts(d::DataFrame, path::String)
    counts = combine(groupby(d, [:YEAR, :GROUP]), nrow => :rows, :WEIGHT => sum => :weighted_rows)
    CSV.write(path, counts)
end

function run_analysis(data_csv::String, out_dir::String, bootstrap_reps::Int, seed::Int)
    fig_dir = joinpath(out_dir, "figures")
    tab_dir = joinpath(out_dir, "tables")
    ensure_dir(fig_dir); ensure_dir(tab_dir)
    df = read_pipeline_csv(data_csv)
    d = prepare_analysis_sample(df)
    df = DataFrame()
    GC.gc()

    @info "Analysis sample" rows=nrow(d) years=sort(unique(d.YEAR))
    write_group_counts(d, joinpath(out_dir, "analysis_group_counts.csv"))
    add_adjusted_wages!(d)

    n_bins_list = sort(unique(vcat(SENSITIVITY_BINS, [BASELINE_N_BINS])))
    rng = MersenneTwister(seed)
    q_parts = DataFrame[]; s_parts = DataFrame[]; g_parts = DataFrame[]
    for sub in groupby(d, :YEAR; sort=true)
        q, s, gg = analyze_year(DataFrame(sub), rng, bootstrap_reps, n_bins_list)
        year = Int(sub.YEAR[1])
        CSV.write(joinpath(tab_dir, "quantile_replicates_$year.csv"), q)
        CSV.write(joinpath(tab_dir, "summary_replicates_$year.csv"), s)
        CSV.write(joinpath(tab_dir, "gini_replicates_$year.csv"), gg)
        push!(q_parts, q); push!(s_parts, s); push!(g_parts, gg)
        GC.gc()
    end

    qrep = vcat(q_parts...)
    srep = vcat(s_parts...)
    grep = vcat(g_parts...)
    qci = ci_table(qrep, [:YEAR, :wage_mode, :branch, :branch_label, :p],
        [:R, :g_i, :g_p, :WM0, :WM_gap_dollars, :WM_gap_share, :Y_WM, :Y_WW, :Y_MM, :Y_MW])
    sci = ci_table(srep, [:YEAR, :wage_mode, :branch, :branch_label],
        [:mean_g_p, :mean_g_i, :mean_R, :mean_WM_gap_dollars, :avg_g_p, :avg_g_i, :avg_R, :avg_WM_gap_dollars, :upper_tail_avg_g_p])
    gci = ci_table(grep, [:YEAR, :wage_mode, :branch, :branch_label, :counterfactual, :N_BINS],
        [:gini_actual, :gini_cf, :delta_gini, :percent_gini_reduction, :removed_mass_weighted, :transfer_per_non_wm_worker])

    CSV.write(joinpath(tab_dir, "quantile_replicates_all_years.csv"), qrep)
    CSV.write(joinpath(tab_dir, "summary_replicates_all_years.csv"), srep)
    CSV.write(joinpath(tab_dir, "gini_replicates_all_years.csv"), grep)
    CSV.write(joinpath(tab_dir, "quantile_estimates_with_bootstrap_ci.csv"), qci)
    CSV.write(joinpath(tab_dir, "summary_estimates_with_bootstrap_ci.csv"), sci)
    CSV.write(joinpath(tab_dir, "gini_estimates_with_bootstrap_ci.csv"), gci)
    make_figures(qci, sci, gci, fig_dir)

    open(joinpath(out_dir, "diagnostics.txt"), "w") do io
        println(io, "Excess White male privilege Julia pipeline diagnostics")
        println(io, repeat("=", 60))
        println(io, "Input CSV: $data_csv")
        println(io, "Output directory: $out_dir")
        println(io, "Analysis rows: $(nrow(d))")
        println(io, "Years: $(join(sort(unique(d.YEAR)), ", "))")
        println(io, "Bootstrap reps: $bootstrap_reps")
        println(io, "Bootstrap: Exponential(1) multiplier weights within year")
        println(io, "Quantile grid: $(join(P_GRID, ", "))")
        println(io, "Baseline Gini bins: $BASELINE_N_BINS")
        println(io, "Sensitivity bins: $(join(n_bins_list, ", "))")
        println(io)
        println(io, "Sample restrictions:")
        println(io, "Ages $MIN_AGE to $MAX_AGE")
        println(io, "Employed only: $REQUIRE_EMPLOYED")
        println(io, "Full-time full-year: $FULL_TIME_FULL_YEAR")
        println(io, "Minimum usual hours: $MIN_USUAL_HOURS")
        println(io, "Minimum WKSWORK2 code: $MIN_WKSWORK2_CODE")
        println(io)
        println(io, "Wage adjustment:")
        println(io, PRICE_BASIS_NOTE)
        println(io, "Log weekly wages are residualized separately by year.")
        println(io, "Controls: age, age squared, usual hours, education, state, metro, coarse occupation, coarse industry.")
        println(io, "Group indicators are not included in the adjustment.")
    end

    @info "Done" out_dir=out_dir
end

function main()
    opts = parse_args(ARGS)
    try
        if opts.retrieve_data && (opts.analyze_only || opts.figures_only)
            error("--retrieve-data cannot be combined with --analyze-only or --figures-only.")
        end
        if opts.figures_only
            run_figures_only(opts.out_dir)
            return
        end
        data_csv = opts.data_csv
        if opts.analyze_only
            isfile(data_csv) || error("CSV not found: $data_csv")
        else
            key = opts.api_key === nothing ? get(ENV, API_KEY_ENVVAR, "") : opts.api_key
            isempty(key) && error("No IPUMS API key found. Set IPUMS_API_KEY or pass --api-key.")
            data_csv = download_ipums_extract(key, opts.samples, opts.extract_dir, opts.data_csv;
                force=opts.force_download, poll_seconds=opts.poll_seconds)
        end
        opts.download_only && return
        run_analysis(data_csv, opts.out_dir, opts.bootstrap_reps, opts.seed)
    catch err
        println(stderr, "Something went wrong.")
        showerror(stderr, err)
        println(stderr, "\n\nCommon fixes:")
        println(stderr, "1. Run: julia --project=. -e 'using Pkg; Pkg.instantiate()'")
        println(stderr, "2. Set the API key with: \$env:IPUMS_API_KEY='your_key_here'")
        println(stderr, "3. If IPUMS rejects a sample, pass a narrower --samples list.")
        println(stderr, "4. If IPUMS rejects a variable, edit src/Config.jl.")
        println(stderr, "5. For a fast check, use --bootstrap-reps 20.")
        exit(1)
    end
end
