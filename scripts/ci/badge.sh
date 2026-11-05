#!/bin/bash
# Write a flat "label | value" badge SVG to stdout, styled like GitLab's own.
#   badge.sh LABEL VALUE [COLOR]
# Text widths are estimated at 7px per character, which suits the short labels
# and version strings it is used for.
set -euo pipefail

label="$1"
value="$2"
color="${3:-#1f78d1}"

lw=$(( ${#label} * 7 + 10 ))
vw=$(( ${#value} * 7 + 10 ))
w=$(( lw + vw ))

cat <<EOF
<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="20" role="img" aria-label="${label}: ${value}">
  <linearGradient id="s" x2="0" y2="100%">
    <stop offset="0" stop-color="#bbb" stop-opacity=".1"/>
    <stop offset="1" stop-opacity=".1"/>
  </linearGradient>
  <clipPath id="r"><rect width="${w}" height="20" rx="3" fill="#fff"/></clipPath>
  <g clip-path="url(#r)">
    <rect width="${lw}" height="20" fill="#555"/>
    <rect x="${lw}" width="${vw}" height="20" fill="${color}"/>
    <rect width="${w}" height="20" fill="url(#s)"/>
  </g>
  <g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11">
    <text x="$(( lw / 2 ))" y="15" fill="#010101" fill-opacity=".3">${label}</text>
    <text x="$(( lw / 2 ))" y="14">${label}</text>
    <text x="$(( lw + vw / 2 ))" y="15" fill="#010101" fill-opacity=".3">${value}</text>
    <text x="$(( lw + vw / 2 ))" y="14">${value}</text>
  </g>
</svg>
EOF
