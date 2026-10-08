#!/bin/zsh

if ! is_arg_present "$IS_PREVIEW" && [[ $TERM != "linux" ]]; then
    herdr
fi
