#!/usr/bin/env sh

set -eu

input=$(cat)

fields=$(printf '%s' "$input" | jq -r '
    (.context_window.current_usage // {}) as $u
    | (.model.display_name // "-"),
      (.workspace.current_dir // .cwd // ""),
      (.effort.level // "-"),
      (.transcript_path // ""),
      (($u.input_tokens // 0) + ($u.cache_creation_input_tokens // 0) + ($u.cache_read_input_tokens // 0)),
      (.context_window.used_percentage // 0)')
{
    IFS= read -r model
    IFS= read -r cwd
    IFS= read -r think
    IFS= read -r transcript
    IFS= read -r context_tokens
    IFS= read -r context_percentage
} <<EOF
$fields
EOF

if [ -n "${NO_COLOR:-}" ]; then
    blue='' mauve='' teal='' green='' yellow='' red='' surface='' overlay='' reset=''
else
    escape=$(printf '\033')
    blue="${escape}[38;2;137;180;250m"    # #89b4fa 模型
    mauve="${escape}[38;2;203;166;247m"   # #cba6f7 思考等级 / 分支
    teal="${escape}[38;2;148;226;213m"    # #94e2d5 目录
    green="${escape}[38;2;166;227;161m"   # #a6e3a1 安全 / 新增
    yellow="${escape}[38;2;249;226;175m"  # #f9e2af 告警
    red="${escape}[38;2;243;139;168m"     # #f38ba8 危险 / 删除
    surface="${escape}[38;2;69;71;90m"    # #45475a 分隔符
    overlay="${escape}[38;2;108;112;134m" # #6c7086 次要信息
    reset="${escape}[0m"
fi

sep() {
    printf ' %s│%s ' "$surface" "$reset"
}

branch=-
if [ -d "$cwd/.git" ] || git -C "$cwd" rev-parse --git-dir >/dev/null 2>&1; then
    branch=$(git -C "$cwd" symbolic-ref --quiet --short HEAD 2>/dev/null \
        || git -C "$cwd" rev-parse --short HEAD 2>/dev/null \
        || printf '%s' '-')
fi

case "$cwd" in
    */) directory=${cwd%/}; directory=${directory##*/} ;;
    *) directory=${cwd##*/} ;;
esac
[ -n "$directory" ] || directory=/

scan_range() {   # 文件 起始offset 结束offset
    tail -c "+$(( $2 + 1 ))" "$1" 2>/dev/null | head -c "$(( $3 - $2 ))"
}

scan_transcript() {
    scan_file=$1
    scan_side=$2                  # 1 = 连 isSidechain 行一起算（subagent 自己那份）
    [ -r "$scan_file" ] || return 0
    scan_size=$(wc -c < "$scan_file" 2>/dev/null) || return 0
    scan_state="$state_dir/${scan_file##*/}.state"

    scan_off=0 scan_last= scan_i=0 scan_o=0 scan_c=0 scan_r=0
    if [ -r "$scan_state" ]; then
        read -r scan_off scan_last scan_i scan_o scan_c scan_r < "$scan_state" 2>/dev/null || true
    fi
    case "${scan_off}${scan_i}${scan_o}${scan_c}${scan_r}" in
        '' | *[!0-9]*) scan_off=0 scan_last= scan_i=0 scan_o=0 scan_c=0 scan_r=0 ;;
    esac
    if [ "${scan_size:-0}" -lt "${scan_off:-0}" ]; then   # 文件被截断/换掉 → 重头扫
        scan_off=0 scan_last= scan_i=0 scan_o=0 scan_c=0 scan_r=0
    fi

    scan_end=$scan_size
    if [ "$scan_size" -gt "$scan_off" ]; then
        read -r scan_nl scan_tail <<EOF
$(scan_range "$scan_file" "$scan_off" "$scan_end" | tail -n 1 | wc -lc)
EOF
        [ "$scan_nl" -gt 0 ] || scan_end=$(( scan_size - scan_tail ))
    fi

    if [ "$scan_end" -gt "$scan_off" ]; then
        # 逐行解析，坏行跳过；jq 整体失败则沿用旧状态，下一轮再试。
        scan_new=$(scan_range "$scan_file" "$scan_off" "$scan_end" \
            | jq -nRr --arg last "${scan_last:-}" --arg side "$scan_side" '
                reduce (inputs | fromjson? | objects | select(.message.usage?)) as $r
                    ({last: $last, i: 0, o: 0, c: 0, r: 0};
                    if $side != "1" and $r.isSidechain == true then .
                    elif $r.isApiErrorMessage == true then .
                    elif ($r.message.id // "-") == .last then .
                    else $r.message.usage as $u
                        | .last = ($r.message.id // "-")
                        | .i += ($u.input_tokens // 0)
                        | .o += ($u.output_tokens // 0)
                        | .c += ($u.cache_creation_input_tokens // 0)
                        | .r += ($u.cache_read_input_tokens // 0)
                    end)
                | "\(if .last == "" then "-" else .last end) \(.i) \(.o) \(.c) \(.r)"' 2>/dev/null) || scan_new=
        if [ -n "$scan_new" ]; then
            read -r scan_last scan_di scan_do scan_dc scan_dr <<EOF
$scan_new
EOF
            scan_i=$(( scan_i + scan_di ))
            scan_o=$(( scan_o + scan_do ))
            scan_c=$(( scan_c + scan_dc ))
            scan_r=$(( scan_r + scan_dr ))
            { printf '%s %s %s %s %s %s\n' "$scan_end" "$scan_last" \
                "$scan_i" "$scan_o" "$scan_c" "$scan_r" > "$scan_state.$$" \
                && mv "$scan_state.$$" "$scan_state"; } 2>/dev/null || :
        fi
    fi

    SESS_IN=$(( ${SESS_IN:-0} + scan_i ))
    SESS_OUT=$(( ${SESS_OUT:-0} + scan_o ))
    SESS_CC=$(( ${SESS_CC:-0} + scan_c ))
    SESS_CR=$(( ${SESS_CR:-0} + scan_r ))
}

session_total() {
    SESS_IN=0 SESS_OUT=0 SESS_CC=0 SESS_CR=0
    [ -n "$transcript" ] && [ -r "$transcript" ] || { printf '0'; return; }

    state_dir=${TMPDIR:-/tmp}
    scan_transcript "$transcript" 0

    sess_stem=${transcript##*/}
    sess_stem=${sess_stem%.jsonl}
    sess_dir=${transcript%/*}
    for sess_cand in "$sess_dir/subagents" "$sess_dir/$sess_stem/subagents"; do
        [ -d "$sess_cand" ] || continue
        while IFS= read -r sess_f; do
            [ -n "$sess_f" ] || continue
            scan_transcript "$sess_f" 1
        done <<EOF
$(find "$sess_cand" -type f -name 'agent-*.jsonl' 2>/dev/null)
EOF
    done

    printf '%s' "$(( SESS_IN + SESS_OUT + SESS_CC + SESS_CR ))"
}

# 将 token 数格式化为易读的 k 或 M 单位。
format_tokens() {
    awk -v value="$1" 'BEGIN {
        if (value >= 1000000) printf "%.1fM", value / 1000000
        else if (value >= 1000) printf "%.1fk", value / 1000
        else printf "%d", value
    }'
}

context_tokens=$(printf '%.0f' "$context_tokens" 2>/dev/null) || context_tokens=0
context_percentage=$(printf '%.1f' "$context_percentage" 2>/dev/null) || context_percentage=0
context_percentage_int=$(printf '%.0f' "$context_percentage" 2>/dev/null) || context_percentage_int=0

if [ "$context_percentage_int" -ge 90 ]; then
    context_color=$red
elif [ "$context_percentage_int" -ge 70 ]; then
    context_color=$yellow
else
    context_color=$green
fi

# 上下文占用条 —— 10 格，非零时至少点亮 1 格，避免「明明用了却全空」。
filled=$(awk -v p="$context_percentage" 'BEGIN {
    if (p < 0) p = 0
    if (p > 100) p = 100
    n = int(p / 10 + 0.5)
    if (p > 0 && n < 1) n = 1
    if (n > 10) n = 10
    printf "%d", n
}')

bar=''
i=1
while [ "$i" -le 10 ]; do
    if [ "$i" -le "$filled" ]; then
        bar="${bar}█"
    else
        bar="${bar}░"
    fi
    i=$((i + 1))
done

context=$(format_tokens "$context_tokens")
total=$(format_tokens "$(session_total)")

# ---------------------------------------------------------------------------
# 输出
# ---------------------------------------------------------------------------
printf '%s%s%s %s%s%s' "$blue" "$model" "$reset" "$mauve" "$think" "$reset"
sep
printf '%s%s %s%s%%%s %s· %s%s' "$context_color" "$bar" "$context_color" "$context_percentage_int" "$reset" "$overlay" "$context" "$reset"
sep
printf '%s󰉋 %s%s' "$teal" "$directory" "$reset"
sep
printf '%s󰘬 %s%s' "$mauve" "$branch" "$reset"
sep
printf '%sΣ %s%s\n' "$overlay" "$total" "$reset"
