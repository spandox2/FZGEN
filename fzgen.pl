#!/usr/bin/env perl
use strict;
use warnings;
use File::Path qw(make_path);
use File::Basename;

# ── Config parser ─────────────────────────────────────────────────────────────

sub parse_config {
    my ($file) = @_;
    open(my $fh, '<', $file) or die "Cannot open config: $file\n";

    my %config = (
        app     => {},
        scenes  => [],
        default => '',
        struct  => [],
        events  => [],
    );

    my $section = '';
    while (my $line = <$fh>) {
        chomp $line;
        $line =~ s/#.*//;       # strip comments
        $line =~ s/^\s+|\s+$//g; # trim
        next unless length $line;

        if ($line =~ /^\[(\w+)\]$/) {
            $section = $1;
            next;
        }

        if ($section eq 'app') {
            if ($line =~ /^(\w+)\s*=\s*(.+)$/) {
                $config{app}{$1} = $2;
            }
        } elsif ($section eq 'scenes') {
            if ($line =~ /^(\w+)\s*=\s*default$/) {
                push @{$config{scenes}}, $1;
                $config{default} = $1;
            } else {
                push @{$config{scenes}}, $line;
            }
        } elsif ($section eq 'struct') {
            push @{$config{struct}}, $line;
        } elsif ($section eq 'events') {
            push @{$config{events}}, $line;
        }
    }
    close $fh;
    return %config;
}

# ── Naming helpers ────────────────────────────────────────────────────────────
# app_id:    kyberwrite         (lowercase, used in filenames and function names)
# AppName:   KyberWrite         (PascalCase, used in type names)
# SCENE:     MENU               (uppercase, used in enum values)
# scene:     menu               (lowercase, used in function names)

sub to_pascal { join('', map { ucfirst(lc($_)) } split(/[_\s]+/, $_[0])) }
sub to_lower  { lc($_[0]) }
sub to_upper  { uc($_[0]) }

# ── Marker helpers ────────────────────────────────────────────────────────────

sub marker_begin { "// \@FZGEN_BEGIN $_[0]" }
sub marker_end   { "// \@FZGEN_END $_[0]" }

# Replace a marked block in existing file content, or append if not found.
# Returns the updated content.
sub replace_marked_block {
    my ($content, $tag, $new_block) = @_;
    my $begin = quotemeta(marker_begin($tag));
    my $end   = quotemeta(marker_end($tag));

    if ($content =~ /$begin.*?$end/s) {
        $content =~ s/$begin.*?$end/marker_begin($tag) . "\n" . $new_block . marker_end($tag)/se;
    } else {
        # Block doesn't exist yet — append it
        $content .= "\n" . marker_begin($tag) . "\n" . $new_block . marker_end($tag) . "\n";
    }
    return $content;
}

# ── File writer ───────────────────────────────────────────────────────────────
# If file exists, update marked blocks only.
# If file doesn't exist, write the whole thing.

sub write_file {
    my ($path, $content) = @_;
    make_path(dirname($path));
    if (-e $path) {
        print "  [UPDATE] $path\n";
        open(my $fh, '>', $path) or die "Cannot write $path: $!\n";
        print $fh $content;
        close $fh;
    } else {
        print "  [CREATE] $path\n";
        open(my $fh, '>', $path) or die "Cannot write $path: $!\n";
        print $fh $content;
        close $fh;
    }
}

sub read_file {
    my ($path) = @_;
    return '' unless -e $path;
    open(my $fh, '<', $path) or die "Cannot read $path: $!\n";
    my $content = do { local $/; <$fh> };
    close $fh;
    return $content;
}

# ── Generators ────────────────────────────────────────────────────────────────

sub gen_fam {
    my (%cfg) = @_;
    my $app = $cfg{app};
    my $id       = $app->{id};
    my $name     = $app->{name};
    my $author   = $app->{author}   // 'Unknown';
    my $category = $app->{category} // 'Misc';
    my $stack    = $app->{stack_size} // '2 * 1024';

    return <<FAM;
App(
    appid="$id",
    name="$name",
    apptype=FlipperAppType.EXTERNAL,
    entry_point="${id}_app",
    requires=["gui", "dialogs"],
    stack_size=$stack,
    fap_icon="${id}_icon.png",
    fap_category="$category",
    fap_author="$author",
    fap_version="0.1.0",
    fap_description="$name Flipper Zero application",
    fap_icon_assets="icons",
)
FAM
}


# ── Placeholder icon ──────────────────────────────────────────────────────────
# 10x10 1-bit PNG — simple box border, embedded as base64 so no external
# dependencies are needed. Replaces the missing icon that blocks compilation.

my $ICON_B64 = "iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKAQAAAAClSfIQAAAAFklEQVR4nGP8f5Cl8QATAwMmYvx/EABWFQTWb371jQAAAABJRU5ErkJggg==";

sub gen_icon {
    require MIME::Base64;
    return MIME::Base64::decode_base64($ICON_B64);
}

sub write_icon {
    my ($path) = @_;
    if (-e $path) {
        print "  [SKIP]   $path (already exists)\n";
        return;
    }
    make_path(dirname($path));
    open(my $fh, '>:raw', $path) or die "Cannot write $path: $!\n";
    print $fh gen_icon();
    close $fh;
    print "  [CREATE] $path\n";
}

sub gen_app_h {
    my (%cfg) = @_;
    my $id       = $cfg{app}{id};
    my $name     = $cfg{app}{name};
    my $pascal   = to_pascal($name);
    my @scenes   = @{$cfg{scenes}};
    my @struct   = @{$cfg{struct}};
    my @events   = @{$cfg{events}};

    # Scene enum block
    my $scene_enum = join("\n", map { "    ${pascal}Scene$_," } @scenes);
    $scene_enum .= "\n    ${pascal}SceneCount,";

    # View enum block
    my $view_enum = join("\n", map { "    ${pascal}View$_," } @scenes);
    $view_enum .= "\n    ${pascal}ViewCount,";

    # Event enum block
    my $event_enum = join("\n", map { "    ${pascal}Event$_," } @events);

    # Struct fields block
    my $struct_fields = join("\n", map { "    $_;" } @struct);

    # Widget/view member declarations for each scene
    my $view_members = '';
    for my $scene (@scenes) {
        $view_members .= "    Widget*  " . lc($scene) . "_widget;\n";
    }

    my $content = read_file("${id}_app.h");
    if (!$content) {
        $content = <<HEADER;
#pragma once

#include <furi.h>
#include <furi_hal.h>
#include <gui/gui.h>
#include <gui/view_dispatcher.h>
#include <gui/scene_manager.h>
#include <gui/modules/submenu.h>
#include <gui/modules/popup.h>
#include <gui/modules/widget.h>
#include <notification/notification_messages.h>

// \@FZGEN_BEGIN scene_enum
// \@FZGEN_END scene_enum

// \@FZGEN_BEGIN view_enum
// \@FZGEN_END view_enum

// \@FZGEN_BEGIN event_enum
// \@FZGEN_END event_enum

typedef struct {
    Gui*             gui;
    ViewDispatcher*  view_dispatcher;
    SceneManager*    scene_manager;
    NotificationApp* notifications;

// \@FZGEN_BEGIN struct_views
// \@FZGEN_END struct_views

// \@FZGEN_BEGIN struct_fields
// \@FZGEN_END struct_fields
} ${pascal}App;
HEADER
    }

    # Update each marked block
    $content = replace_marked_block($content, 'scene_enum',
        "typedef enum {\n$scene_enum\n} ${pascal}Scene;\n");

    $content = replace_marked_block($content, 'view_enum',
        "typedef enum {\n$view_enum\n} ${pascal}View;\n");

    $content = replace_marked_block($content, 'event_enum',
        "typedef enum {\n$event_enum\n} ${pascal}CustomEvent;\n");

    $content = replace_marked_block($content, 'struct_views', $view_members);

    $content = replace_marked_block($content, 'struct_fields', $struct_fields . "\n");

    return $content;
}

sub gen_scene_h {
    my (%cfg) = @_;
    my $id     = $cfg{app}{id};
    my $pascal = to_pascal($cfg{app}{name});
    my @scenes = @{$cfg{scenes}};

    # Forward declarations block
    my $decls = '';
    for my $scene (@scenes) {
        my $lower = lc($scene);
        $decls .= <<DECL;
void ${id}_scene_${lower}_on_enter(void* context);
bool ${id}_scene_${lower}_on_event(void* context, SceneManagerEvent event);
void ${id}_scene_${lower}_on_exit(void* context);

DECL
    }

    my $content = read_file("scenes/${id}_scene.h");
    if (!$content) {
        $content = <<SCENE_H;
#pragma once

#include <gui/scene_manager.h>
#include "../${id}_app.h"

// \@FZGEN_BEGIN scene_decls
// \@FZGEN_END scene_decls

extern const SceneManagerHandlers ${id}_scene_handlers;
SCENE_H
    }

    $content = replace_marked_block($content, 'scene_decls', $decls);
    return $content;
}

sub gen_scene_config {
    my (%cfg) = @_;
    my $id     = $cfg{app}{id};
    my @scenes = @{$cfg{scenes}};

    my $enter = join("\n", map { "    ${id}_scene_" . lc($_) . "_on_enter," } @scenes);
    my $event = join("\n", map { "    ${id}_scene_" . lc($_) . "_on_event," } @scenes);
    my $exit  = join("\n", map { "    ${id}_scene_" . lc($_) . "_on_exit,"  } @scenes);
    my $pascal = to_pascal($cfg{app}{name});

    return <<CONFIG;
#include "${id}_scene.h"

static void (*const ${id}_on_enter_handlers[])(void*) = {
$enter
};

static bool (*const ${id}_on_event_handlers[])(void*, SceneManagerEvent) = {
$event
};

static void (*const ${id}_on_exit_handlers[])(void*) = {
$exit
};

const SceneManagerHandlers ${id}_scene_handlers = {
    .on_enter_handlers = ${id}_on_enter_handlers,
    .on_event_handlers = ${id}_on_event_handlers,
    .on_exit_handlers  = ${id}_on_exit_handlers,
    .scene_num         = ${pascal}SceneCount,
};
CONFIG
}

sub gen_scene_file {
    my ($scene, %cfg) = @_;
    my $id     = $cfg{app}{id};
    my $pascal = to_pascal($cfg{app}{name});
    my $lower  = lc($scene);

    my $content = read_file("scenes/${id}_scene_${lower}.c");
    if (!$content) {
        # Brand new file — generate full skeleton
        $content = <<SCENE;
#include "${id}_scene.h"

// \@FZGEN_BEGIN ${lower}_on_enter
void ${id}_scene_${lower}_on_enter(void* context) {
    furi_assert(context);
    ${pascal}App* app = context;
    UNUSED(app);
// \@FZGEN_END ${lower}_on_enter
    // TODO: add your on_enter logic here
// \@FZGEN_BEGIN ${lower}_on_enter_close
    view_dispatcher_switch_to_view(app->view_dispatcher, ${pascal}View${scene});
}
// \@FZGEN_END ${lower}_on_enter_close

// \@FZGEN_BEGIN ${lower}_on_event
bool ${id}_scene_${lower}_on_event(void* context, SceneManagerEvent event) {
    furi_assert(context);
    ${pascal}App* app = context;
    UNUSED(app);
    UNUSED(event);
    bool consumed = false;
    // TODO: handle events here
    return consumed;
}
// \@FZGEN_END ${lower}_on_event

// \@FZGEN_BEGIN ${lower}_on_exit
void ${id}_scene_${lower}_on_exit(void* context) {
    furi_assert(context);
    ${pascal}App* app = context;
    UNUSED(app);
// \@FZGEN_END ${lower}_on_exit
    // TODO: add your on_exit cleanup here
// \@FZGEN_BEGIN ${lower}_on_exit_close
}
// \@FZGEN_END ${lower}_on_exit_close
SCENE
    }
    # If file exists, we don't touch it — user owns it
    return $content;
}

sub gen_main_c {
    my (%cfg) = @_;
    my $id     = $cfg{app}{id};
    my $pascal = to_pascal($cfg{app}{name});
    my @scenes = @{$cfg{scenes}};
    my $default = $cfg{default} || $scenes[0];

    # alloc block — one widget per scene
    my $alloc_views = '';
    for my $scene (@scenes) {
        my $lower = lc($scene);
        $alloc_views .= <<ALLOC;
    app->${lower}_widget = widget_alloc();
    view_dispatcher_add_view(
        app->view_dispatcher, ${pascal}View${scene}, widget_get_view(app->${lower}_widget));
ALLOC
    }

    # free block
    my $free_views = join("\n",
        map { "    view_dispatcher_remove_view(app->view_dispatcher, ${pascal}View$_);" }
        @scenes);
    my $free_widgets = join("\n",
        map { "    widget_free(app->" . lc($_) . "_widget);" }
        @scenes);

    my $content = read_file("${id}.c");
    if (!$content) {
        $content = <<MAIN;
#include "${id}_app.h"
#include "scenes/${id}_scene.h"

static bool ${id}_scene_custom_callback(void* context, uint32_t custom_event) {
    furi_assert(context);
    ${pascal}App* app = context;
    return scene_manager_handle_custom_event(app->scene_manager, custom_event);
}

static bool ${id}_scene_back_callback(void* context) {
    furi_assert(context);
    ${pascal}App* app = context;
    return scene_manager_handle_back_event(app->scene_manager);
}

static ${pascal}App* ${id}_alloc(void) {
    ${pascal}App* app = malloc(sizeof(${pascal}App));

    app->gui           = furi_record_open(RECORD_GUI);
    app->notifications = furi_record_open(RECORD_NOTIFICATION);

    app->scene_manager = scene_manager_alloc(&${id}_scene_handlers, app);
    app->view_dispatcher = view_dispatcher_alloc();
    view_dispatcher_set_event_callback_context(app->view_dispatcher, app);
    view_dispatcher_set_custom_event_callback(
        app->view_dispatcher, ${id}_scene_custom_callback);
    view_dispatcher_set_navigation_event_callback(
        app->view_dispatcher, ${id}_scene_back_callback);
    view_dispatcher_attach_to_gui(
        app->view_dispatcher, app->gui, ViewDispatcherTypeFullscreen);

// \@FZGEN_BEGIN alloc_views
// \@FZGEN_END alloc_views

    // TODO: initialize your custom state fields here

    return app;
}

static void ${id}_free(${pascal}App* app) {
    furi_assert(app);

// \@FZGEN_BEGIN free_views
// \@FZGEN_END free_views

    view_dispatcher_free(app->view_dispatcher);
    scene_manager_free(app->scene_manager);

    furi_record_close(RECORD_NOTIFICATION);
    furi_record_close(RECORD_GUI);

    free(app);
}

int32_t ${id}_app(void* p) {
    UNUSED(p);
    ${pascal}App* app = ${id}_alloc();
    scene_manager_next_scene(app->scene_manager, ${pascal}Scene${default});
    view_dispatcher_run(app->view_dispatcher);
    ${id}_free(app);
    return 0;
}
MAIN
    }

    $content = replace_marked_block($content, 'alloc_views', $alloc_views);
    $content = replace_marked_block($content, 'free_views',
        "$free_views\n$free_widgets\n");

    return $content;
}

# ── Main ──────────────────────────────────────────────────────────────────────

die "Usage: fzgen.pl <config.ini> <output_dir>\n" unless @ARGV == 2;

my ($config_file, $out_dir) = @ARGV;

my %cfg = parse_config($config_file);

my $id = $cfg{app}{id} or die "Config must have [app] id\n";

# Change to output dir
make_path($out_dir);
chdir($out_dir) or die "Cannot chdir to $out_dir: $!\n";
make_path("scenes");

print "Generating project: $id\n";

# Always regenerate these (no custom code lives in them)
write_file("application.fam",           gen_fam(%cfg));
write_icon("${id}_icon.png");
write_file("scenes/${id}_scene_config.c", gen_scene_config(%cfg));

# These get marker-based updates
write_file("${id}_app.h",               gen_app_h(%cfg));
write_file("scenes/${id}_scene.h",      gen_scene_h(%cfg));
write_file("${id}.c",                   gen_main_c(%cfg));

# Scene files — only created if missing, never overwritten
for my $scene (@{$cfg{scenes}}) {
    my $lower = lc($scene);
    my $path  = "scenes/${id}_scene_${lower}.c";
    if (-e $path) {
        print "  [SKIP]   $path (already exists)\n";
    } else {
        write_file($path, gen_scene_file($scene, %cfg));
    }
}

print "Done.\n";

