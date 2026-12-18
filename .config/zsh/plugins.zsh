# 加载 zsh 包管理
declare -A ZINIT
source $HOME/.local/share/zinit/zinit.git/zinit.zsh

# 灰色建议
zinit ice lucid wait="0" atload='_zsh_autosuggest_start'
zinit light zsh-users/zsh-autosuggestions

# 下载补全插件- 提供补全规则数据
zinit ice lucid wait='0'
zinit light zsh-users/zsh-completions

# 高亮
zinit ice lucid wait='0'
zinit light zdharma-continuum/fast-syntax-highlighting

# shell 主题
zinit ice depth=1
zinit light romkatv/powerlevel10k

# 自定义补全
fpath=("$XDG_CONFIG_HOME/zsh/completions" $fpath)

if (( $+commands[rex] )) && [[ ! -s "${ZINIT[COMPLETIONS_DIR]}/_rex" ]]; then
    mkdir -p -- "${ZINIT[COMPLETIONS_DIR]}" &&
        rex completion zsh > "${ZINIT[COMPLETIONS_DIR]}/_rex"
fi

if (( $+commands[gopass] )) && [[ ! -s "${ZINIT[COMPLETIONS_DIR]}/_gopass" ]]; then
    mkdir -p -- "${ZINIT[COMPLETIONS_DIR]}" &&
        gopass completion zsh > "${ZINIT[COMPLETIONS_DIR]}/_gopass"
fi

# 加载补全数据
ZINIT[ZCOMPDUMP_PATH]="$HOME/.cache/zsh/zcompdump"
autoload -Uz compinit
zicompinit
