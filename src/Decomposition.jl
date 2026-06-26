struct GroupArrays
    wage::Vector{Float64}
    weight::Vector{Float64}
    order::Vector{Int}
    wage_sorted::Vector{Float64}
end

function group_arrays(dy::DataFrame, wage_col::Symbol)
    out = Dict{String,GroupArrays}()
    for group in ALL_GROUPS
        g = dy[dy.GROUP .== group, :]
        wage = Float64.(g[!, wage_col])
        weight = Float64.(g.WEIGHT)
        order = sortperm(wage)
        out[group] = GroupArrays(wage, weight, order, wage[order])
    end
    return out
end

function boot_weights(arr::Dict{String,GroupArrays}, rng::AbstractRNG, rep::Int)
    out = Dict{String,Vector{Float64}}()
    for group in ALL_GROUPS
        base = arr[group].weight
        out[group] = rep == 0 ? copy(base) : base .* randexp(rng, length(base))
    end
    return out
end

function nanmean(v::Vector{Float64})
    good = filter(isfinite, v)
    return isempty(good) ? NaN : mean(good)
end

function compute_decomposition_rows(year::Int, rep::Int, wage_mode::String, arr, wg)
    q_rows = NamedTuple[]
    s_rows = NamedTuple[]
    means = Dict{String,Float64}()
    qs = Dict{String,Vector{Float64}}()
    for group in ALL_GROUPS
        a = arr[group]
        means[group] = weighted_mean(a.wage, wg[group])
        qs[group] = weighted_quantile_sorted(a.wage_sorted, wg[group][a.order], P_GRID)
    end
    for branch in ["Black", "Hispanic"]
        spec = BRANCHES[branch]
        mt = structural_terms(means["White men"], means["White women"], means[spec["men"]], means[spec["women"]])
        gp_list = Float64[]; gi_list = Float64[]; rr_list = Float64[]; dollar_list = Float64[]; top_gp_list = Float64[]
        for (i, p) in pairs(P_GRID)
            st = structural_terms(qs["White men"][i], qs["White women"][i], qs[spec["men"]][i], qs[spec["women"]][i])
            push!(q_rows, (; YEAR=year, replicate=rep, wage_mode=wage_mode, branch=branch,
                branch_label=spec["label"], p=Float64(p),
                R=st["R"], g_i=st["g_i"], g_p=st["g_p"], WM0=st["WM0"],
                WM_gap_dollars=st["WM_gap_dollars"], WM_gap_share=st["WM_gap_share"],
                Y_WM=st["Y_WM"], Y_WW=st["Y_WW"], Y_MM=st["Y_MM"], Y_MW=st["Y_MW"]))
            push!(gp_list, st["g_p"]); push!(gi_list, st["g_i"]); push!(rr_list, st["R"]); push!(dollar_list, st["WM_gap_dollars"])
            p >= 0.75 && push!(top_gp_list, st["g_p"])
        end
        push!(s_rows, (; YEAR=year, replicate=rep, wage_mode=wage_mode, branch=branch, branch_label=spec["label"],
            mean_g_p=mt["g_p"], mean_g_i=mt["g_i"], mean_R=mt["R"], mean_WM_gap_dollars=mt["WM_gap_dollars"],
            avg_g_p=nanmean(gp_list), avg_g_i=nanmean(gi_list), avg_R=nanmean(rr_list),
            avg_WM_gap_dollars=nanmean(dollar_list), upper_tail_avg_g_p=nanmean(top_gp_list)))
    end
    return q_rows, s_rows
end

function compute_gini_rows(year::Int, rep::Int, wage_mode::String, arr, wg, n_bins_list::Vector{Int})
    rows = NamedTuple[]
    bin_cache = Dict(n => Dict(g => rank_bins(arr[g].wage, wg[g], n) for g in ALL_GROUPS) for n in n_bins_list)
    for branch in ["Black", "Hispanic"]
        spec = BRANCHES[branch]
        branch_groups = ["White men", "White women", spec["men"], spec["women"]]
        for n_bins in n_bins_list
            bins = bin_cache[n_bins]
            scale_by_bin = Dict{Int,Float64}()
            for b in 1:n_bins
                means = Dict{String,Float64}()
                stable = true
                for group in branch_groups
                    mask = bins[group] .== b
                    n_unw = count(mask)
                    n_w = n_unw > 0 ? sum(wg[group][mask]) : 0.0
                    mu = n_unw > 0 ? weighted_mean(arr[group].wage[mask], wg[group][mask]) : NaN
                    means[group] = mu
                    if n_unw < MIN_UNWEIGHTED_CELL_N || n_w < MIN_WEIGHTED_CELL_N || !isfinite(mu) || mu <= 0
                        stable = false
                    end
                end
                wm0 = safe_ratio(means[spec["men"]] * means["White women"], means[spec["women"]])
                scale = safe_ratio(wm0, means["White men"])
                scale_by_bin[b] = stable && isfinite(scale) && scale > 0 ? scale : 1.0
            end

            wages_actual = Vector{Float64}[]
            weights = Vector{Float64}[]
            wages_remove = Vector{Float64}[]
            removed_mass = 0.0
            non_wm_weight = 0.0
            for group in branch_groups
                x = arr[group].wage
                w = wg[group]
                cf = copy(x)
                if group == "White men"
                    scales = [scale_by_bin[b] for b in bins[group]]
                    cf = x .* scales
                    removed_mass = sum(w .* max.(x .- cf, 0.0))
                else
                    non_wm_weight += sum(w)
                end
                push!(wages_actual, x); push!(weights, w); push!(wages_remove, cf)
            end
            transfer = non_wm_weight > 0 ? removed_mass / non_wm_weight : 0.0
            wages_redistribute = Vector{Float64}[]
            for (group, x_remove) in zip(branch_groups, wages_remove)
                push!(wages_redistribute, group == "White men" ? copy(x_remove) : x_remove .+ transfer)
            end
            x_all = reduce(vcat, wages_actual)
            w_all = reduce(vcat, weights)
            remove_all = reduce(vcat, wages_remove)
            redis_all = reduce(vcat, wages_redistribute)
            ga = weighted_gini(x_all, w_all)
            gr = weighted_gini(remove_all, w_all)
            gd = weighted_gini(redis_all, w_all)
            for (method, gcf) in [("remove", gr), ("redistribute", gd)]
                push!(rows, (; YEAR=year, replicate=rep, wage_mode=wage_mode, branch=branch, branch_label=spec["label"],
                    counterfactual=method, N_BINS=n_bins, gini_actual=ga, gini_cf=gcf, delta_gini=ga - gcf,
                    percent_gini_reduction=ga > 0 ? 100 * (ga - gcf) / ga : NaN,
                    removed_mass_weighted=removed_mass, transfer_per_non_wm_worker=transfer))
            end
        end
    end
    return rows
end

function analyze_year(dy::DataFrame, rng::AbstractRNG, bootstrap_reps::Int, n_bins_list::Vector{Int})
    year = Int(dy.YEAR[1])
    @info "Analyzing year" year=year rows=nrow(dy)
    arrays_by_mode = Dict("raw" => group_arrays(dy, :WAGE_RAW), "adjusted" => group_arrays(dy, :WAGE_ADJUSTED))
    q_rows = NamedTuple[]; s_rows = NamedTuple[]; g_rows = NamedTuple[]
    for wage_mode in ["raw", "adjusted"]
        arr = arrays_by_mode[wage_mode]
        for rep in 0:bootstrap_reps
            (rep == 0 || rep % 25 == 0) && @info "Bootstrap replicate" year=year wage_mode=wage_mode rep=rep total=bootstrap_reps
            wg = boot_weights(arr, rng, rep)
            q, s = compute_decomposition_rows(year, rep, wage_mode, arr, wg)
            gg = compute_gini_rows(year, rep, wage_mode, arr, wg, n_bins_list)
            append!(q_rows, q); append!(s_rows, s); append!(g_rows, gg)
        end
    end
    return DataFrame(q_rows), DataFrame(s_rows), DataFrame(g_rows)
end
