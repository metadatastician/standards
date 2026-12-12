#!/usr/bin/env julia
# SPDX-License-Identifier: MPL-2.0
using SHA

const checkpoint = "f1bcd760600990128a4c517d92a986d06cd1b289"
const archive_path = "9-archive/rhodium-standard-repositories"
const expected_tree = "b810990cf4f05cd45657e5e4d39ba817f186129a"
const expected_digest = "be219a47037a6e8930c7e8ec6931148662eea364d21aef0302fc4d992a94ab04"

function restore(repo, destination)
    target = abspath(destination)
    (ispath(target) || islink(target)) && error("destination already exists: $target")
    git = `git --no-replace-objects -C $repo`
    tree = readchomp(`$git rev-parse $checkpoint:$archive_path`)
    tree == expected_tree || error("archive tree identity mismatch")
    listing = split(read(`$git ls-tree -rz $tree`, String), '\0'; keepempty=false)
    length(listing) == 1116 || error("incomplete archive inventory")
    entries = map(listing) do row
        metadata, path = split(row, '\t'; limit=2)
        mode, kind, oid = split(metadata)
        mode == "100644" && kind == "blob" || error("unexpected object at $path")
        any(part -> part in ("", ".", ".."), split(path, '/')) && error("unsafe path: $path")
        (; mode, path, oid)
    end

    # Export attributes and checkout filters can omit files or change their bytes.
    # Read the objects directly and publish the directory only after verification.
    mktempdir(dirname(target)) do staging
        snapshot = mkdir(joinpath(staging, "snapshot"))
        manifest = IOBuffer()
        requests = IOBuffer(join((entry.oid for entry in entries), "\n") * "\n")
        open(pipeline(`$git cat-file --batch`; stdin=requests), "r") do objects
            for (; mode, path, oid) in entries
                header = split(readline(objects))
                length(header) == 3 && header[1] == oid && header[2] == "blob" ||
                    error("missing or unexpected Git object for $path")
                size = parse(Int, header[3])
                bytes = read(objects, size)
                length(bytes) == size && read(objects, UInt8) == 0x0a ||
                    error("truncated object for $path")
                file = joinpath(snapshot, path)
                ispath(file) && error("filesystem cannot distinguish archived path $path")
                mkpath(dirname(file))
                write(file, bytes)
                chmod(file, 0o644)
                write(manifest, mode, UInt8(0), path, UInt8(0), sha256(read(file)))
            end
            eof(objects) || error("unexpected trailing Git data")
        end
        bytes2hex(sha256(take!(manifest))) == expected_digest ||
            error("restored paths, modes or file bytes differ from the preservation receipt")
        mv(snapshot, target)
    end
    println("Restored and verified ", length(entries), " files in ", target)
end

length(ARGS) == 2 || error("usage: restore-rsr-archive.jl GIT_REPOSITORY NEW_DIRECTORY")
restore(ARGS...)
