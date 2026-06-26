function weighted_mean(x::AbstractVector, w::AbstractVector)::Float64
    num = 0.0
    den = 0.0
    for (xi, wi) in zip(x, w)
        if isfinite(xi) && finite_positive(wi)
            num += xi * wi
            den += wi
        end
    end
    return den > 0 ? num / den : NaN
end

function weighted_quantile_sorted(x_sorted::Vector{Float64}, w_sorted::Vector{Float64}, probs::Vector{Float64})
    ok = [isfinite(x_sorted[i]) && finite_positive(w_sorted[i]) for i in eachindex(x_sorted)]
    x = x_sorted[ok]
    w = w_sorted[ok]
    isempty(x) && return fill(NaN, length(probs))
    cw = cumsum(w)
    total = cw[end]
    total <= 0 && return fill(NaN, length(probs))
    cdf = clamp.((cw .- 0.5 .* w) ./ total, 0.0, 1.0)
    out = Vector{Float64}(undef, length(probs))
    for (j, p) in pairs(probs)
        if p <= cdf[1]
            out[j] = x[1]
        elseif p >= cdf[end]
            out[j] = x[end]
        else
            k = searchsortedfirst(cdf, p)
            x0, x1 = x[k-1], x[k]
            c0, c1 = cdf[k-1], cdf[k]
            out[j] = c1 == c0 ? x1 : x0 + (p - c0) * (x1 - x0) / (c1 - c0)
        end
    end
    return out
end

function weighted_gini(x0::Vector{Float64}, w0::Vector{Float64})::Float64
    ok = [isfinite(x0[i]) && finite_positive(w0[i]) && x0[i] >= 0 for i in eachindex(x0)]
    x = x0[ok]
    w = w0[ok]
    isempty(x) && return NaN
    order = sortperm(x)
    x = x[order]
    w = w[order]
    W = sum(w)
    mu = W > 0 ? sum(w .* x) / W : NaN
    (W <= 0 || !isfinite(mu) || mu <= 0) && return NaN
    cw = cumsum(w)
    return sum(w .* x .* (2.0 .* cw .- w .- W)) / (W^2 * mu)
end

safe_ratio(num, den) = (!isfinite(num) || !isfinite(den) || den == 0) ? NaN : Float64(num / den)

function structural_terms(y_wm, y_ww, y_mm, y_mw)::Dict{String,Float64}
    ys = [y_wm, y_ww, y_mm, y_mw]
    if any(y -> !isfinite(y) || y <= 0, ys)
        return Dict("Y_WM" => y_wm, "Y_WW" => y_ww, "Y_MM" => y_mm, "Y_MW" => y_mw,
            "R" => NaN, "g_i" => NaN, "g_p" => NaN, "WM0" => NaN,
            "WM_gap_dollars" => NaN, "WM_gap_share" => NaN)
    end
    additive = y_mm * y_ww
    cumulative = y_mw * y_wm
    wm0 = safe_ratio(additive, y_mw)
    wm_gap = isfinite(wm0) ? y_wm - wm0 : NaN
    return Dict(
        "Y_WM" => y_wm, "Y_WW" => y_ww, "Y_MM" => y_mm, "Y_MW" => y_mw,
        "R" => safe_ratio(cumulative, additive),
        "g_i" => safe_ratio(additive - cumulative, additive),
        "g_p" => safe_ratio(cumulative - additive, cumulative),
        "WM0" => wm0,
        "WM_gap_dollars" => wm_gap,
        "WM_gap_share" => safe_ratio(wm_gap, y_wm),
    )
end
