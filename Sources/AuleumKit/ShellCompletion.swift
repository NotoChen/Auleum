import Foundation

/// 生成 `auleumctl` 的 zsh / bash 补全脚本。
public enum ShellCompletion {
    public enum Shell: String, CaseIterable, Sendable {
        case zsh
        case bash
    }

    public static let subcommands: [(name: String, summary: String)] = [
        ("on", "Raise the blackout curtain"),
        ("protect", "Raise the curtain with a timed protection duration"),
        ("scene", "Activate a preset scene (away, meeting, guest, focus)"),
        ("off", "Request unlock via Touch ID / password"),
        ("remote", "Control remote compatibility mode (on, off, auto, status)"),
        ("panic", "Emergency force exit without authentication"),
        ("status", "Print daemon status as JSON"),
        ("doctor", "Run full diagnostics"),
        ("windows", "List capturable application windows as JSON"),
        ("capture", "Capture screen, region, window, or app as PNG"),
        ("record", "Start or stop H.264 MP4 recording"),
        ("audit", "Inspect or verify the tamper-evident audit chain"),
        ("install-agent", "Install launchd Login Item"),
        ("uninstall-agent", "Remove launchd Login Item"),
        ("agent-status", "Inspect launchd Login Item status"),
        ("completion", "Print shell completion script (zsh or bash)"),
    ]

    public static func script(for shell: Shell) -> String {
        switch shell {
        case .zsh:
            return zshScript()
        case .bash:
            return bashScript()
        }
    }

    private static func zshScript() -> String {
        let commandEntries = subcommands
            .map { "        '\($0.name):\($0.summary)'" }
            .joined(separator: "\n")
        let scenes = AuleumScene.allCases.map(\.rawValue).joined(separator: " ")

        return """
        #compdef auleumctl

        _auleumctl() {
            local -a commands
            commands=(
        \(commandEntries)
            )

            if (( CURRENT == 2 )); then
                _describe -t commands 'auleumctl command' commands
                return
            fi

            case "${words[2]}" in
                on|protect)
                    _arguments \\
                        '--minutes[Protection duration in minutes]:minutes:' \\
                        '--display-id[Target display ID]:display id:'
                    ;;
                scene)
                    if (( CURRENT == 3 )); then
                        _values 'scene' \(scenes)
                    else
                        _arguments \\
                            '--minutes[Override protection duration in minutes]:minutes:' \\
                            '--display-id[Target display ID]:display id:'
                    fi
                    ;;
                remote)
                    if (( CURRENT == 3 )); then
                        _values 'remote mode' on off auto status
                    fi
                    ;;
                capture)
                    _arguments \\
                        '--out[Output PNG path]:file:_files' \\
                        '--all[Capture all displays]' \\
                        '--display[Display index or all]:display:(0 1 all)' \\
                        '--display-id[Target display ID]:display id:' \\
                        '--region[Region x,y,w,h]:region:' \\
                        '--window[Window ID]:window id:' \\
                        '--app[Application name or bundle ID]:app:' \\
                        '--cursor[Include mouse cursor]' \\
                        '--client[Caller name for audit log]:client:'
                    ;;
                record)
                    if (( CURRENT == 3 )); then
                        _values 'record action' start stop
                    elif [[ "${words[3]}" == "start" ]]; then
                        _arguments \\
                            '--out[Output MP4 path]:file:_files' \\
                            '--display[Display index]:display:(0 1)' \\
                            '--display-id[Target display ID]:display id:' \\
                            '--window[Window ID]:window id:' \\
                            '--app[Application name or bundle ID]:app:' \\
                            '--fps[Frames per second]:fps:(10 15 24 30 60)' \\
                            '--bitrate[Bitrate in bits per second]:bitrate:(4000000 8000000 12000000)' \\
                            '--client[Caller name for audit log]:client:'
                    fi
                    ;;
                audit)
                    _arguments \\
                        '--verify[Verify audit hash chain integrity]'
                    ;;
                completion)
                    if (( CURRENT == 3 )); then
                        _values 'shell' zsh bash
                    fi
                    ;;
            esac
        }

        if [ "$funcstack[1]" = "_auleumctl" ]; then
            _auleumctl "$@"
        else
            compdef _auleumctl auleumctl
        fi
        """
    }

    private static func bashScript() -> String {
        let names = subcommands.map(\.name).joined(separator: " ")
        let scenes = AuleumScene.allCases.map(\.rawValue).joined(separator: " ")

        return """
        _auleumctl_complete() {
            local cur prev cmd
            COMPREPLY=()
            cur="${COMP_WORDS[COMP_CWORD]}"
            prev="${COMP_WORDS[COMP_CWORD-1]}"
            cmd="${COMP_WORDS[1]}"

            if [[ ${COMP_CWORD} -eq 1 ]]; then
                COMPREPLY=( $(compgen -W "\(names)" -- "${cur}") )
                return 0
            fi

            case "${cmd}" in
                on|protect)
                    COMPREPLY=( $(compgen -W "--minutes --display-id" -- "${cur}") )
                    ;;
                scene)
                    if [[ ${COMP_CWORD} -eq 2 ]]; then
                        COMPREPLY=( $(compgen -W "\(scenes)" -- "${cur}") )
                    else
                        COMPREPLY=( $(compgen -W "--minutes --display-id" -- "${cur}") )
                    fi
                    ;;
                remote)
                    if [[ ${COMP_CWORD} -eq 2 ]]; then
                        COMPREPLY=( $(compgen -W "on off auto status" -- "${cur}") )
                    fi
                    ;;
                capture)
                    if [[ "${prev}" == "--out" ]]; then
                        COMPREPLY=( $(compgen -f -- "${cur}") )
                    else
                        COMPREPLY=( $(compgen -W "--out --all --display --display-id --region --window --app --cursor --client" -- "${cur}") )
                    fi
                    ;;
                record)
                    if [[ ${COMP_CWORD} -eq 2 ]]; then
                        COMPREPLY=( $(compgen -W "start stop" -- "${cur}") )
                    elif [[ "${COMP_WORDS[2]}" == "start" ]]; then
                        if [[ "${prev}" == "--out" ]]; then
                            COMPREPLY=( $(compgen -f -- "${cur}") )
                        else
                            COMPREPLY=( $(compgen -W "--out --display --display-id --window --app --fps --bitrate --client" -- "${cur}") )
                        fi
                    fi
                    ;;
                audit)
                    COMPREPLY=( $(compgen -W "--verify" -- "${cur}") )
                    ;;
                completion)
                    if [[ ${COMP_CWORD} -eq 2 ]]; then
                        COMPREPLY=( $(compgen -W "zsh bash" -- "${cur}") )
                    fi
                    ;;
            esac
            return 0
        }

        complete -F _auleumctl_complete auleumctl
        """
    }
}
