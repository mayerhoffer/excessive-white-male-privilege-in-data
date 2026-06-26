function ipums_headers(api_key::String)
    return ["Authorization" => api_key, "Content-Type" => "application/json"]
end

function submit_extract(api_key::String, samples::Vector{String})::Int
    sample_obj = Dict(s => Dict{String,Any}() for s in samples)
    var_obj = Dict(v => Dict{String,Any}() for v in VARIABLES)
    payload = Dict(
        "description" => "Julia replication: Excess White male privilege long-series wage Gini pipeline",
        "dataStructure" => Dict("rectangular" => Dict("on" => "P")),
        "dataFormat" => "csv",
        "samples" => sample_obj,
        "variables" => var_obj,
    )
    url = "https://api.ipums.org/extracts?collection=usa&version=2"
    resp = HTTP.post(url, ipums_headers(api_key), JSON3.write(payload); readtimeout=120)
    body = String(resp.body)
    resp.status in 200:299 || error("IPUMS extract submission failed ($(resp.status)): $body")
    parsed = JSON3.read(body)
    return Int(parsed[:number])
end

function get_extract(api_key::String, number::Int)
    url = "https://api.ipums.org/extracts/$number?collection=usa&version=2"
    resp = HTTP.get(url, ipums_headers(api_key); readtimeout=120)
    body = String(resp.body)
    resp.status in 200:299 || error("IPUMS extract status failed ($(resp.status)): $body")
    return JSON3.read(body)
end

function wait_for_extract(api_key::String, number::Int, poll_seconds::Int)
    while true
        info = get_extract(api_key, number)
        status = String(info[:status])
        @info "IPUMS extract $number status: $status"
        if haskey(info, :downloadLinks) && !isempty(info[:downloadLinks]) && status in ("completed", "produced")
            return info
        elseif status in ("failed", "canceled", "cancelled")
            error("IPUMS extract $number ended with status: $status")
        end
        sleep(poll_seconds)
    end
end

function download_url(api_key::String, url::String, dest::String)
    resp = HTTP.get(url, ["Authorization" => api_key]; readtimeout=300)
    resp.status in 200:299 || error("Download failed ($(resp.status)) for $url")
    open(dest, "w") do io
        write(io, resp.body)
    end
    return dest
end

function download_ipums_extract(api_key::String, samples::Vector{String}, extract_dir::String, data_csv::String; force::Bool=false, poll_seconds::Int=60)
    if isfile(data_csv) && !force
        @info "CSV already exists; skipping download" data_csv
        return data_csv
    end
    ensure_dir(extract_dir)
    ensure_dir(dirname(data_csv))
    @info "Submitting IPUMS USA extract" samples=samples variables=VARIABLES
    number = submit_extract(api_key, samples)
    @info "Submitted extract" number=number
    info = wait_for_extract(api_key, number, poll_seconds)
    links = info[:downloadLinks]
    data_link = haskey(links, :data) ? links[:data][:url] : nothing
    data_link === nothing && error("No data download link returned for extract $number.")
    gz_path = joinpath(extract_dir, "ipums_$(number).csv.gz")
    download_url(api_key, String(data_link), gz_path)

    if haskey(links, :ddiCodebook)
        download_url(api_key, String(links[:ddiCodebook][:url]), joinpath(extract_dir, "ipums_$(number).xml"))
    elseif haskey(links, :basicCodebook)
        download_url(api_key, String(links[:basicCodebook][:url]), joinpath(extract_dir, "ipums_$(number).cbk"))
    end

    open(data_csv, "w") do out
        open(gz_path) do compressed
            stream = GzipDecompressorStream(compressed)
            write(out, read(stream))
            close(stream)
        end
    end
    @info "Wrote decompressed CSV" data_csv=data_csv
    return data_csv
end
