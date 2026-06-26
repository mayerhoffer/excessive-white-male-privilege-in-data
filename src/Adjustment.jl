function rank_bins(wage::Vector{Float64}, weight::Vector{Float64}, n_bins::Int)::Vector{Int}
    isempty(wage) && return Int[]
    order = sortperm(wage)
    ws = weight[order]
    cw = cumsum(ws)
    total = isempty(cw) ? 0.0 : cw[end]
    total <= 0 && return ones(Int, length(wage))
    ranks = clamp.((cw .- 0.5 .* ws) ./ total, 0.0, 1.0)
    bins_s = min.(floor.(Int, ranks .* n_bins) .+ 1, n_bins)
    out = Vector{Int}(undef, length(wage))
    out[order] = bins_s
    return out
end

function zscore_fill(v::Vector{Float64})::Vector{Float64}
    good = filter(isfinite, v)
    fillv = isempty(good) ? 0.0 : median(good)
    z = [isfinite(x) ? x : fillv for x in v]
    sdv = std(z)
    if isfinite(sdv) && sdv > 0
        return (z .- mean(z)) ./ sdv
    end
    return z
end

function sparse_dummies(dy::DataFrame, cat_cols::Vector{String})
    n = nrow(dy)
    col_index = Dict{String,Int}()
    rows = Int[]
    cols = Int[]
    vals = Float64[]
    next_col = 0
    for c in cat_cols
        sym = Symbol(c)
        has_column(dy, sym) || continue
        raw = [isfinite(to_float(x)) ? string(Int(round(to_float(x)))) : "missing" for x in dy[!, sym]]
        levels = sort(unique(raw))
        isempty(levels) && continue
        baseline = levels[1]
        for i in 1:n
            raw[i] == baseline && continue
            key = c * "=" * raw[i]
            if !haskey(col_index, key)
                next_col += 1
                col_index[key] = next_col
            end
            push!(rows, i); push!(cols, col_index[key]); push!(vals, 1.0)
        end
    end
    return sparse(rows, cols, vals, n, next_col)
end

function weighted_residualized_wage_year(dy::DataFrame)::Vector{Float64}
    y = log.(dy.WAGE_RAW)
    w = dy.WEIGHT
    year_mean = weighted_mean(y, w)

    cont_cols = [c for c in CONTROL_CONTINUOUS if has_column(dy, c)]
    cont_parts = [zscore_fill(to_float.(dy[!, Symbol(c)])) for c in cont_cols]
    cat_cols = [c for c in CONTROL_CATEGORICAL if has_column(dy, c)]

    n = nrow(dy)
    X_dense = hcat(ones(n), cont_parts...)
    X_sparse = sparse_dummies(dy, cat_cols)
    X = hcat(sparse(X_dense), X_sparse)
    sw = sqrt.(w)
    Xw = spdiagm(sw) * X
    yw = y .* sw
    try
        beta = Xw \ yw
        resid = y .- Vector(X * beta)
        return exp.(year_mean .+ resid)
    catch err
        @warn "Weighted least squares failed; using demeaned log wages" year=dy.YEAR[1] err=err
        return exp.(fill(year_mean, n))
    end
end

function add_adjusted_wages!(d::DataFrame)
    d.WAGE_ADJUSTED = fill(NaN, nrow(d))
    for sub in groupby(d, :YEAR)
        year = sub.YEAR[1]
        @info "Residualizing wages" year=year rows=nrow(sub)
        adj = weighted_residualized_wage_year(DataFrame(sub))
        d.WAGE_ADJUSTED[parentindices(sub)[1]] = adj
        GC.gc()
    end
    return d
end
