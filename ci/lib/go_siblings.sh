#!/usr/bin/env bash
# Offline sibling `replace ... => ../...` helpers for ci/*.sh. Source this file; do not execute it.
#
#   go_sibling_replaces <root>     prints `<modpath>\t<target>\t<dest>` per local sibling replace
#   missing_sibling_replace <root> prints `<target>\t<dest>` and returns 0 when any target lacks
#                                  go.mod; returns 1 when all exist (or none are declared)

go_sibling_replaces() {
  local root="$1"
  local gomod="$root/go.mod"
  [[ -f "$gomod" ]] || return 0
  local line modpath target dest
  while IFS= read -r line; do
    modpath="$(awk '{ if ($1 == "replace") print $2; else print $1 }' <<<"$line")"
    target="$(sed -n 's/.*=>[[:space:]]*\(\.\.[^[:space:]]*\).*/\1/p' <<<"$line")"
    [[ -n "$modpath" && -n "$target" ]] || continue
    dest="$(realpath -m "$root/$target")"
    printf '%s\t%s\t%s\n' "$modpath" "$target" "$dest"
  done < <(grep -E '^[[:space:]]*(replace[[:space:]]+)?[^[:space:]]+[[:space:]]+(v[^[:space:]]+[[:space:]]+)?=>[[:space:]]*\.\.' "$gomod" || true)
}

missing_sibling_replace() {
  local root="$1"
  local target dest
  while IFS=$'\t' read -r _ target dest; do
    [[ -n "$target" ]] || continue
    if [[ ! -e "$dest/go.mod" ]]; then
      printf '%s\t%s\n' "$target" "$dest"
      return 0
    fi
  done < <(go_sibling_replaces "$root")
  return 1
}
