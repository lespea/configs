function mpv-binaural --wraps mpv --description 'Play a film with virtual 7.1 speakers on headphones'
    set -l preset 'Movies Binaural'
    set -l prev (easyeffects -a output)[1]
    set -l started

    # Own config name, so unrelated filter-chain.conf.d fragments aren't loaded
    if not systemctl --user -q is-active binaural-sink.service
        systemd-run --user --quiet --collect --unit=binaural-sink \
            --property=BindsTo=pipewire.service --property=After=pipewire.service \
            pipewire -c binaural.conf
        or return
        set started 1
    end

    # Also runs if the terminal is closed mid-film
    function __mpv_binaural_restore --on-event fish_exit \
        --inherit-variable preset --inherit-variable prev --inherit-variable started
        functions -e __mpv_binaural_restore
        if test -n "$prev" -a "$prev" != "$preset"
            easyeffects -l $prev
        end
        if set -q started[1]
            systemctl --user stop binaural-sink.service
        end
    end

    set -l ret 1
    for i in (seq 30)
        if pactl list short sinks | string match -qr '\tbinaural\t'
            set ret 0
            break
        end
        sleep 0.1
    end

    if test $ret -eq 0
        easyeffects -l $preset
        command mpv --profile=binaural $argv
        set ret $status
    else
        echo 'binaural sink did not appear' >&2
    end

    functions -q __mpv_binaural_restore
    and __mpv_binaural_restore
    return $ret
end
