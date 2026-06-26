function quantile_clean(v::AbstractVector, p::Float64)
    good = sort(filter(x -> x !== missing && isfinite(Float64(x)), collect(v)))
    isempty(good) && return NaN
    pos = 1 + (length(good) - 1) * p
    lo = floor(Int, pos)
    hi = ceil(Int, pos)
    lo == hi && return Float64(good[lo])
    return Float64(good[lo] + (pos - lo) * (good[hi] - good[lo]))
end

function ci_table(df::DataFrame, keys::Vector{Symbol}, vals::Vector{Symbol})::DataFrame
    point = df[df.replicate .== 0, :]
    boot = df[df.replicate .> 0, :]
    rows = NamedTuple[]
    for g0 in groupby(point, keys)
        row = Dict{Symbol,Any}()
        for k in keys
            row[k] = g0[1, k]
        end
        gb = boot
        for k in keys
            gb = gb[gb[!, k] .== row[k], :]
        end
        for v in vals
            row[v] = g0[1, v]
            row[Symbol(string(v), "_lo")] = nrow(gb) > 0 ? quantile_clean(gb[!, v], CI_LO) : NaN
            row[Symbol(string(v), "_hi")] = nrow(gb) > 0 ? quantile_clean(gb[!, v], CI_HI) : NaN
            row[Symbol(string(v), "_se")] = nrow(gb) > 0 ? std(skipmissing(gb[!, v])) : NaN
        end
        push!(rows, (; row...))
    end
    return DataFrame(rows)
end

svg_escape(x) = replace(string(x), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")
