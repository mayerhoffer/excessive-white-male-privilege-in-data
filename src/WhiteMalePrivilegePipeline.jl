module WhiteMalePrivilegePipeline

using CSV
using CodecZlib
using DataFrames
using HTTP
using JSON3
using LinearAlgebra
using Printf
using Random
using SparseArrays
using Statistics

include("Config.jl")
include("DataPrep.jl")
include("IpumsExtract.jl")
include("InputSample.jl")
include("WeightedStats.jl")
include("Adjustment.jl")
include("Decomposition.jl")
include("Tables.jl")
include("Figures.jl")
include("Pipeline.jl")

end
