library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library nsl_video, work;
use nsl_video.terminal.all;

package screen is

  -- Label screen layout on the 26x10 terminal of a 160x80 panel: a
  -- status row of glyphs, each with its own color, then one value per
  -- row.
  constant screen_columns_c : natural := 26;

  constant screen_color_background_c : natural := 0;
  constant screen_color_value_c : natural := 1;
  constant screen_color_heart_c : natural := 2;
  constant screen_color_sync_c : natural := 3;
  constant screen_color_lock_c : natural := 4;
  constant screen_color_title_c : natural := 5;
  constant screen_color_time_c : natural := 6;
  constant screen_color_skew_c : natural := 7;
  constant screen_color_offset_c : natural := 8;
  constant screen_color_count_c : natural := 9;

  constant screen_labels_c : label_vector(0 to 12) := (
    text_label(0, 0, 1, screen_color_heart_c, screen_color_background_c),
    text_label(0, 2, 4, screen_color_sync_c, screen_color_background_c),
    text_label(0, 7, 4, screen_color_lock_c, screen_color_background_c),
    text_label(0, 12, 14, screen_color_title_c, screen_color_background_c),
    text_label(1, 0, screen_columns_c, screen_color_time_c, screen_color_background_c),
    text_label(2, 0, screen_columns_c, screen_color_skew_c, screen_color_background_c),
    text_label(3, 0, screen_columns_c, screen_color_value_c, screen_color_background_c),
    text_label(4, 0, screen_columns_c, screen_color_offset_c, screen_color_background_c),
    text_label(5, 0, screen_columns_c, screen_color_value_c, screen_color_background_c),
    text_label(6, 0, screen_columns_c, screen_color_value_c, screen_color_background_c),
    text_label(7, 0, screen_columns_c, screen_color_value_c, screen_color_background_c),
    text_label(8, 0, screen_columns_c, screen_color_value_c, screen_color_background_c),
    text_label(9, 0, screen_columns_c, screen_color_value_c, screen_color_background_c)
    );

  constant screen_text_length_c : natural := labels_text_length(screen_labels_c);

end package;
