{ pkgs, ... }:
let
  # tmux-super-fingers = pkgs.tmuxPlugins.mkTmuxPlugin {
  #   pluginName = "tmux-super-fingers";
  #   version = "unstable-2023-01-06";
  #   src = pkgs.fetchFromGitHub {
  #     owner = "artemave";
  #     repo = "tmux_super_fingers";
  #     rev = "2c12044984124e74e21a5a87d00f844083e4bdf7";
  #     sha256 = "sha256-cPZCV8xk9QpU49/7H8iGhQYK6JwWjviL29eWabuqruc=";
  #   };
  # };
in
{
  programs.tmux = {
    enable = true;
    # default ("screen") has incomplete terminfo; breaks alt-screen TUI
    # rendering/scrollback (e.g. Claude Code) under tmux
    terminal = "tmux-256color";
    historyLimit = 100000;
    keyMode = "vi";
    # address vim mode switching delay
    # https://superuser.com/a/252717/65504
    escapeTime = 0;
    plugins = with pkgs;
      [
        {
          plugin = unstable.tmuxPlugins.catppuccin;
          extraConfig = ''
            set -g @catppuccin_flavor 'mocha'
            set -g @catppuccin_window_status_style "slanted"

            # set -g @catppuccin_window_middle_separator "█ "
            set -g @catppuccin_directory_text " #{=/-32/...:#{s|$USER|~|:#{b:pane_current_path}}} "

            set -g @catppuccin_window_current_number ""
            set -g @catppuccin_window_current_number_color "#{E:@thm_mauve}"
            set -g @catppuccin_window_current_text "#[fg=#{@thm_mauve},bg=#{@thm_surface_1}]#I#[fg=#{@thm_surface_1},bg=#{@thm_mauve}]#[fg=#{@thm_mantle},bg=#{@thm_mauve}]#{?#{!=:#{window_name},}, #W,}"

            set -g @catppuccin_window_number ""
            set -g @catppuccin_window_number_color "#{E:@thm_surface_0}"
            set -g @catppuccin_window_text "#[fg=#{@thm_surface_2},bg=#{@thm_surface_0}] #I#{?#{!=:#{window_name},},  #W,}"

            set -g @catppuccin_window_flags "icon"
          '';
        }
      ];
    extraConfig = ''
      # Start windows and panes at 1, not 0
      set -g base-index 1
      setw -g pane-base-index 1
      # do not notify me about any activity
      set -g monitor-activity off
      # focus events enabled for terminals that support them
      set -g focus-events on
      # tmux messages are displayed for 3 seconds
      set -g display-time 3000
      set -g status on
      set -g set-titles on
      # interval for refreshing statusline
      set -g status-interval 5
      set -g visual-activity on
      set -g status-position bottom
      # renumber windows when some was deleted
      set -g renumber-windows on
      # terminal window name
      set -g set-titles-string '#{b:pane_current_path}'
      # upgrading current terminal
      set -g terminal-overrides ",xterm-256color:Tc"
      # allow escape sequence passthrough for terminal image protocols (Sixel, etc)
      set -g allow-passthrough on
      # tmux defaults to "external", which silently drops OSC 52 coming from
      # applications - so a copy inside herdr never reaches the Windows clipboard
      set -g set-clipboard on
      # no spaces between windows in statusline
      set -g window-status-separator ""

      # automatically set window name to current git directory
      set -g automatic-rename on
      set -g automatic-rename-format '#(basename "$(git -C #{pane_current_path} rev-parse --show-toplevel 2>/dev/null || echo "#{pane_current_path}")")'

      set -g status-left-length 0
      set -g status-left ""
      set -ga status-left "#{?client_prefix,#[fg=#{@thm_red} bold]PREFIX ,#{?#{==:#{pane_mode},copy-mode},#[fg=#{@thm_yellow} bold]COPY ,#[fg=#{@thm_green} bold]NORMAL }}"
      set -g status-right ""

      set -s extended-keys on
      set -as terminal-features 'xterm*:extkeys'
      # tmux defaults to the xterm form, which loses modifier info some TUIs
      # (pi) rely on; csi-u is the unambiguous encoding
      set -s extended-keys-format csi-u

      set-option -g mouse on

      # unbinding unused keys
      unbind &
      unbind .
      unbind ,
      unbind C-b
      unbind C-n
      unbind C-p
      unbind z
      unbind x
      unbind c

      # prefix is C-t
      set -g prefix C-t

      # navigating across panes via hjkl
      bind h select-pane -L
      bind j select-pane -D
      bind k select-pane -U
      bind l select-pane -R

      # resizing panes via shift+hjkl
      bind -r H resize-pane -L 5
      bind -r J resize-pane -D 5
      bind -r K resize-pane -U 5
      bind -r L resize-pane -R 5

      # zoom pane
      bind e resize-pane -Z

      # minimize pane (stash to a hidden window) / restore (pick one, join back)
      bind m break-pane -d -n "min:#{pane_id}"
      bind r choose-tree -w -f "#{m:min:*,#{window_name}}" "join-pane -v -s '%%'"

      # killing current pane with c-k
      bind C-k kill-pane

      # new window
      bind c new-window

      # move window
      bind M command-prompt "move-window -t '%%'"

      # rename window
      bind R command-prompt -I "rename-window #W"

      # c-v/c-h to split horizontally/vertically
      bind C-v split-window -h -c "#{pane_current_path}"
      bind C-h split-window -v -c "#{pane_current_path}"

      # n/p to move next/previous
      bind n next-window
      bind p previous-window

      # inner tmux session prefix
      bind -n C-a send-prefix

      # reload tmux configuration
      bind C-e source-file ~/.config/tmux/tmux.conf \; display-message "Reloaded"
    '';
  };
}
