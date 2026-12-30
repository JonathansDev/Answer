#!/bin/zsh
# Fetch what one CI run keeps besides its logs: pictures that differ from their reference, and the trial app. They
# are sealed under the label Extras and open only with the Phase key in this Mac's Keychain.
#
#   Scripts/Get-Extras.zsh <run id> <new folder>

emulate -L zsh
setopt pipe_fail null_glob extended_glob

root=${0:A:h:h}
fail() { print -u2 -r -- "Get-Extras stopped: $1"; exit 1 }
[[ $1 == <-> && -n $2 ]] || fail "give the run's id, a number, and a folder"
[[ ! -e $2 ]] || fail "$2 exists already"

phase=$(<$root/Scripts/Phase)
work=$(mktemp -d) || exit 1
trap 'rm -rf $work' EXIT
gh run download $1 --repo JonathansDev/$phase --pattern 'Extras *' --dir $work >/dev/null || fail "the run kept none"
for sealed in $work/**/extras.sealed; do
  folder=$2/${sealed:h:t}
  security find-generic-password -s "Fugue $phase Key" -w 2>/dev/null \
    | swift $root/Scripts/Seal.swift open Extras $sealed $work/open.tar.gz || fail "a file does not open"
  mkdir -p $folder && tar -xzf $work/open.tar.gz -C $folder || exit 1
  print -r -- $folder
  ls $folder
done
