#!/bin/bash
# Строка состояния Claude Code: модель | заполнение контекста | стоимость сессии | лимит 5 ч | ветка.
input=$(cat)
model=$(jq -r '.model.display_name // "?"' <<<"$input")
pct=$(jq -r '.context_window.used_percentage // 0' <<<"$input" | cut -d. -f1)
cost=$(jq -r '.cost.total_cost_usd // 0' <<<"$input")
limit=$(jq -r '.rate_limits.five_hour.used_percentage // empty' <<<"$input" | cut -d. -f1)
dir=$(jq -r '.workspace.current_dir // "."' <<<"$input")
branch=$(git -C "$dir" branch --show-current 2>/dev/null)

if   [ "$pct" -ge 75 ]; then color='\033[31m'; hint=' → /compact или /clear'
elif [ "$pct" -ge 50 ]; then color='\033[33m'; hint=''
else                         color='\033[32m'; hint=''; fi
reset='\033[0m'

filled=$((pct / 10)); bar=''
for i in $(seq 1 10); do [ "$i" -le "$filled" ] && bar+='▓' || bar+='░'; done

line="[$model] ${color}${bar} ${pct}%${hint}${reset} | \$$(LC_NUMERIC=C printf '%.2f' "$cost")"
[ -n "$limit" ] && line+=" | 5ч: ${limit}%"
[ -n "$branch" ] && line+=" | $branch"
printf '%b\n' "$line"
