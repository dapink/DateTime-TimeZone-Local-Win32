use strict;
use warnings;

use constant {
    # The first DateTime::TimeZone that no longer ships its own copy of
    # this module.
    DT_TZ_FLOOR => '1.80',
    SECONDS_PER_HOUR => 60 * 60,
    SECONDS_PER_DAY  => 24 * 60 * 60,
    MINUTES_PER_HOUR => 60,
    # How many of the next clock changes to check around, and how far ahead
    # to look for them.
    CLOCK_CHANGES      => 2,
    CLOCK_CHANGE_DAYS  => 400,
};

use File::Temp qw( tempfile );
use MIME::Base64 qw( encode_base64 );
use Test::More 0.88;

# DateTime::TimeZone installs this module on Windows, so on a new machine this
# module is tested before DateTime is installed. Skip only in that case.
eval {
    require DateTime;
    require DateTime::TimeZone::Local;
    1;
} or do {
    # First line only, without the long @INC list.
    ( my $why = $@ ) =~ s/(?: in \@INC|\n).*//s;
    plan skip_all =>
        "These tests run only when DateTime and DateTime::TimeZone are present ($why).";
};

# Outside the eval, so that a module that does not load fails the test.
require DateTime::TimeZone::Local::Win32;

{
    # A git checkout of DateTime::TimeZone has no version; treat it as new
    # enough.
    my $dt_tz_version = DateTime::TimeZone->VERSION();
    if ( defined $dt_tz_version
        && !eval { DateTime::TimeZone->VERSION(DT_TZ_FLOOR); 1 } ) {
        plan skip_all => "These tests need DateTime::TimeZone "
            . DT_TZ_FLOOR . " or newer; $dt_tz_version is installed.";
    }
}

my $Registry;

use Win32::TieRegistry 0.27 ( TiedRef => \$Registry, Delimiter => q{/} );

# The test only reads the registry. It never changes this machine's time zone
# setting, so it needs no administrator rights.

my $WindowsTZKey;
my $TZDataDifference;

# Windows time zones whose IANA time zone the installed DateTime::TimeZone
# cannot load, reported once after all the zones are tested.
my %Unloadable;

# Offset mismatches excused as TODO because Windows and DateTime::TimeZone
# use different releases of the time zone data, listed once at the end.
my %Excused;

# For author testing, the moments at which each Windows time zone's offset is
# compared with IANA's, and Windows' offset at each from .NET: Windows time
# zone => { checks => [ [ description, DateTime ], ... ], windows => [ minutes,
# ... ] or error => why }. Filled by prepare_offset_checks().
my %OffsetChecks;

# True when .NET could not be asked at all (reported once, as one failure).
my $DotNetFailed;

# Also checked a day and half an hour either side of their next clock
# changes: the US rule (02:00 local time), the EU rule (01:00 UTC
# everywhere), and Adelaide (UTC+09:30, with daylight time across the new
# year). Checking every time zone would test Microsoft's data more than this
# module's table: in 2026 Windows still changed Moldova's clocks an hour
# before Moldova did.
my %ClockChangeZones = map { $_ => 1 }
    'Eastern Standard Time',
    'W. Europe Standard Time',
    'Cen. Australia Standard Time';

# Asks .NET's TimeZoneInfo, which applies the registry's rules (TZI and
# Dynamic DST) the way Windows itself does, for Windows' offsets. One
# PowerShell run for all the time zones: each line of the file named by
# DT_TZ_LOCAL_WIN32_MOMENTS is a Windows time zone name and Unix times,
# tab-separated; each output line is the name and the offset in minutes at
# each time, or the name, "error" and why. ASCII only, as -EncodedCommand
# needs UTF-16 and this is converted by inserting a null after each byte.
# Only .NET calls, no cmdlets: loading a cmdlet's module makes PowerShell
# write a progress message to stderr, as XML when stderr is not a console.
my $DOTNET_OFFSETS = <<'END_POWERSHELL';
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
foreach ($line in [IO.File]::ReadAllLines($env:DT_TZ_LOCAL_WIN32_MOMENTS)) {
    $fields = $line.Split("`t")
    try {
        $zone = [TimeZoneInfo]::FindSystemTimeZoneById($fields[0])
        $out = @($fields[0])
        for ($i = 1; $i -lt $fields.Count; $i++) {
            $ticks = 621355968000000000 + [long]$fields[$i] * 10000000
            $instant = [DateTimeOffset]::MinValue.AddTicks($ticks)
            $out += $zone.GetUtcOffset($instant).TotalMinutes
        }
        $out -join "`t"
    }
    catch {
        "$($fields[0])`terror`t$($_.Exception.GetType().Name): $($_.Exception.Message -replace '\s+', ' ')"
    }
}
END_POWERSHELL

# This machine's own time zone, looked up the way DateTime::TimeZone does. If
# Windows has a time zone newer than this module, that should not fail an
# ordinary install, so it is a diag except for the author.
{
    my $tz = eval { DateTime::TimeZone::Local::Win32->FromRegistry() };
    my $error = $@;

    if ($tz) {
        pass( "this machine's Windows time zone gives the IANA time zone '"
                . $tz->name() . q{'} );
    }
    else {
        $error = "Cannot determine local time zone: no Windows time zone was found in the registry.\n"
            if $error eq '';
        diag( "On this machine: $error" );
        fail("this machine's Windows time zone gives an IANA time zone")
            if $ENV{'AUTHOR_TESTING'};
    }
}

{
    my @win_tz_names = windows_tz_names();
    my $table_checks = $ENV{'AUTOMATED_TESTING'}
        || $ENV{'RELEASE_TESTING'}
        || $ENV{'AUTHOR_TESTING'};
    report_environment( scalar @win_tz_names, $table_checks );
    prepare_offset_checks(@win_tz_names) if $ENV{'AUTHOR_TESTING'};

    foreach my $win_tz_name (@win_tz_names) {
        SKIP: {
            unless ($table_checks) {
                skip (
                    "$win_tz_name - Windows time zone in the table (automated, release or author testing only)",
                    4
                );
            }
            test_windows_zone( $win_tz_name, undef );
        }
    }

    my $denver_time_zone_with_newlines = join( '', "Mountain Standard Time", map { chr } qw(  0 10 0 0 0 0 0 0
        82 0 0 0 63 32 0 0 63 120 0 0 32 0 0 0 72 0 0 0 64 116 122 114 101 115
        46 100 108 108 44 45 49 57 50 0 0 0 0 0 1 0 0 0 63 13 0 0 63 63 63 0 63
        13 0 0 1 0 0 0 64 116 122 114 101 115 46 100 108 108 44 45 49 57 49 0 72
        0 0 0 0 0 0 0 63 120 0 0 213 63 63 0 0 0 0 0 0 ) );

    # We test these explicitly because we want to make sure that at
    # least a few known names do work, rather than just relying on
    # looping through a list.
    foreach my $pair (
        [ 'Eastern Standard Time',  'America/New_York' ],
        [ 'Dateline Standard Time', '-1200' ],
        [ 'Israel Standard Time',   'Asia/Jerusalem' ],
        [ $denver_time_zone_with_newlines, 'America/Denver' ],
        ) {
        test_windows_zone( @{$pair} );
    }
}

# Without TimeZoneKeyName, _FindWindowsTZName compares StandardName with each
# time zone's Std and MUI_Std values. On Windows Vista and newer StandardName
# is a resource string such as "@tzres.dll,-112", so check that it equals the
# MUI_Std of the time zone that TimeZoneKeyName names. Read only.
SKIP: {
    skip( 'StandardName and MUI_Std check (author testing only)', 1 )
        unless $ENV{'AUTHOR_TESTING'};

    my $tzi = $Registry->Open(
        'LMachine/SYSTEM/CurrentControlSet/Control/TimeZoneInformation/',
        { Access => Win32::TieRegistry::KEY_READ() }
    );
    my $key_name      = $tzi && $tzi->{'/TimeZoneKeyName'};
    my $standard_name = $tzi && $tzi->{'/StandardName'};
    foreach ( $key_name, $standard_name ) {
        s/\0.*$//s if defined;
    }

    my $mui_std = $WindowsTZKey && defined $key_name && $key_name ne ''
        ? $WindowsTZKey->{"$key_name/MUI_Std"}
        : undef;

    skip( 'StandardName and MUI_Std check needs TimeZoneKeyName and MUI_Std (Windows Vista or newer)', 1 )
        unless defined $mui_std;

    if ( defined $standard_name && $standard_name =~ /^\@/ ) {
        is( $standard_name, $mui_std, "StandardName is the MUI_Std of '$key_name'" );
    }
    else {
        # Text instead of a resource string: whatever set this machine's time
        # zone wrote it that way. Nothing in this module can change that, so
        # it is reported, not failed.
        pass("StandardName is not a resource string, so it is not compared with MUI_Std");
        diag( "StandardName is '"
                . ( defined $standard_name ? $standard_name : '(none)' )
                . "', not a resource string such as '$mui_std'. Without TimeZoneKeyName,"
                . " this machine's time zone would be found only if that text is the Std"
                . " value of a time zone." );
    }

    # Shared values would make that comparison pick the first of them. Not a
    # failure: it only matters on a machine without TimeZoneKeyName.
    my %zones_by_mui_std;
    foreach my $zone ( $WindowsTZKey->SubKeyNames() ) {
        my $value = $WindowsTZKey->{"$zone/MUI_Std"};
        push @{ $zones_by_mui_std{$value} }, $zone if defined $value;
    }
    my @shared = grep { @{ $zones_by_mui_std{$_} } > 1 } sort keys %zones_by_mui_std;
    diag(
        join "\n",
        'These Windows time zones share a MUI_Std value:',
        map { "    $_: " . join( ', ', @{ $zones_by_mui_std{$_} } ) } @shared
    ) if @shared;
}

report_unloadable();
report_excused();

# FromRegistry says which Windows time zone it could not use, and why. These
# replace the registry lookup, so they change nothing on the machine.
{
    no warnings qw( once redefine );

    my $version = qr/(?:\d[\d._]*|in development)/;

    local *DateTime::TimeZone::Local::Win32::_FindWindowsTZName
        = sub { "No Such Standard Time\0trailing data" };

    eval { DateTime::TimeZone::Local::Win32->FromRegistry() };
    like(
        $@,
        qr/\ACannot determine local time zone: the Windows time zone 'No Such Standard Time' is not known to DateTime::TimeZone::Local::Win32 $version\. Install the latest version \(cpanm DateTime::TimeZone::Local::Win32\)/,
        'FromRegistry names a Windows time zone that is not in the table'
    );

    local *DateTime::TimeZone::Local::Win32::_WindowsToIANA
        = sub { 'Pacific/No_Such_Zone' };

    eval { DateTime::TimeZone::Local::Win32->FromRegistry() };
    like(
        $@,
        qr/\ACannot determine local time zone: the Windows time zone 'No Such Standard Time' maps to the IANA time zone 'Pacific\/No_Such_Zone', which DateTime::TimeZone $version cannot load\./,
        'FromRegistry names an IANA time zone that DateTime::TimeZone cannot load'
    );
}

done_testing();

# One message for all the Windows time zones whose IANA time zone the
# installed DateTime::TimeZone cannot load. A newer DateTime::TimeZone fixes
# that, not a new release of this module, so it fails only for the author.
sub report_unloadable {
    my @names = sort keys %Unloadable;

    if (@names) {
        diag(
            join "\n",
            'DateTime::TimeZone '
                . ( DateTime::TimeZone->VERSION() || 'in development' )
                . ' cannot load the IANA time zones that these Windows time zones map to:',
            ( map { "    $_ => $Unloadable{$_}" } @names ),
            'Only the Windows time zones in the registry of this machine were checked.',
            'A machine set to one of them cannot determine its local time zone until',
            'DateTime::TimeZone is upgraded (cpanm DateTime::TimeZone). If this module',
            'is being installed as part of a DateTime::TimeZone upgrade, that upgrade',
            'may already fix this.',
        );
    }

    if ( $ENV{'AUTHOR_TESTING'} ) {
        ok(
            !@names,
            'DateTime::TimeZone can load the IANA time zone of every Windows time zone tested'
        );
    }
}

# One message listing every offset mismatch that was excused as TODO, so
# the log shows them in one place. Excusing them all is right while the data
# releases differ, but it would also hide a wrong mapping in this table.
sub report_excused {
    my @names = sort keys %Excused;

    return unless @names;

    diag(
        join "\n",
        "Offset differences excused as TODO ($TZDataDifference):",
        map { "    $_ - " . join( '; ', @{ $Excused{$_} } ) } @names
    );
}

# For author testing: the moments at which each Windows time zone's offset is
# compared with IANA's, and Windows' offsets at them, all from one run of .NET.
# The moments are instants, so no local time is skipped or ambiguous.
sub prepare_offset_checks {
    my @win_tz_names = @_;

    my $now = time;
    my %epochs;
    foreach my $windows_tz_name (@win_tz_names) {
        my $mapped = DateTime::TimeZone::Local::Win32->_WindowsToIANA($windows_tz_name);
        next unless defined $mapped && DateTime::TimeZone->is_valid_name($mapped);
        my $tz = DateTime::TimeZone->new( name => $mapped );
        my $dt = DateTime->from_epoch( epoch => $now, time_zone => $tz );

        # Typical times, always winter or summer time depending on the
        # hemisphere if daylight time is used, and avoiding Ramadan, when
        # Morocco suspends daylight time. Windows doesn't keep a history of
        # its rules, so these are the next February 1 and August 1 rather than
        # dates that may be in the past.
        my @checks = (
            [ 'current time',        $dt ],
            [ 'time set February 1', get_next_first_of_month( $dt, 2 ) ],
            [ 'time set August 1',   get_next_first_of_month( $dt, 8 ) ],
        );
        push @checks, clock_change_checks( $tz, $now )
            if $ClockChangeZones{$windows_tz_name};

        $OffsetChecks{$windows_tz_name} = { checks => \@checks };
        $epochs{$windows_tz_name} = [ map { $_->[1]->epoch() } @checks ];
    }
    return unless %epochs;

    $TZDataDifference = tz_data_version_difference();

    my ( $windows, $error ) = windows_offsets_from_dotnet(%epochs);
    unless ($windows) {
        $DotNetFailed = 1;
        fail("Windows' offsets come from .NET, through PowerShell");
        diag($error);
        return;
    }

    foreach my $windows_tz_name ( keys %epochs ) {
        my $result = $windows->{$windows_tz_name};
        if ( ref $result ) {
            $OffsetChecks{$windows_tz_name}{windows} = $result;
        }
        else {
            $OffsetChecks{$windows_tz_name}{error} = $result
                || 'PowerShell printed no line for this time zone';
        }
    }
}

# Four checks around each of the next CLOCK_CHANGES clock changes in IANA: a
# day and half an hour before, half an hour and a day after. Half an hour, so
# that a Windows rule an hour early or an hour late is caught either way.
sub clock_change_checks {
    my ( $tz, $now ) = @_;

    my @checks;
    foreach my $change ( next_clock_changes( $tz, $now ) ) {
        my $date = DateTime->from_epoch( epoch => $change, time_zone => $tz )->ymd();
        foreach my $around (
            [ 'a day before',        -SECONDS_PER_DAY ],
            [ 'half an hour before', -SECONDS_PER_HOUR / 2 ],
            [ 'half an hour after',  SECONDS_PER_HOUR / 2 ],
            [ 'a day after',         SECONDS_PER_DAY ],
            ) {
            push @checks, [
                "$around->[0] the clock change on $date",
                DateTime->from_epoch( epoch => $change + $around->[1], time_zone => $tz ),
            ];
        }
    }

    return @checks;
}

# The Unix times of the next CLOCK_CHANGES changes of $tz's UTC offset within
# CLOCK_CHANGE_DAYS days: found day by day, then to the second. Fewer if the
# time zone stops changing its clocks.
sub next_clock_changes {
    my ( $tz, $now ) = @_;

    my $offset_at = sub {
        $tz->offset_for_datetime( DateTime->from_epoch( epoch => $_[0] ) );
    };

    my @changes;
    my $offset = $offset_at->($now);
    for ( my $day = 1; $day <= CLOCK_CHANGE_DAYS && @changes < CLOCK_CHANGES; $day++ ) {
        my $after  = $now + $day * SECONDS_PER_DAY;
        my $next   = $offset_at->($after);
        next if $next == $offset;

        my $before = $after - SECONDS_PER_DAY;
        while ( $after - $before > 1 ) {
            my $middle = int( ( $before + $after ) / 2 );
            if   ( $offset_at->($middle) == $offset ) { $before = $middle }
            else                                      { $after  = $middle }
        }
        push @changes, $after;
        $offset = $next;
    }

    return @changes;
}

# Runs $DOTNET_OFFSETS for Windows time zone => [ Unix times ]. Returns
# { Windows time zone => [ offsets in minutes ] or why not }, or undef and why
# PowerShell could not be run.
sub windows_offsets_from_dotnet {
    my %epochs = @_;

    my ( $fh, $file ) = tempfile( 'dt-tz-local-win32-XXXXXX', TMPDIR => 1, UNLINK => 1 );
    print {$fh} join( "\t", $_, @{ $epochs{$_} } ), "\n" for sort keys %epochs;
    close $fh or return ( undef, "Cannot write $file: $!" );

    ( my $utf16 = $DOTNET_OFFSETS ) =~ s/(.)/$1\0/gs;
    my $encoded = encode_base64( $utf16, '' );

    local $ENV{'DT_TZ_LOCAL_WIN32_MOMENTS'} = $file;
    my @lines = `powershell -NoProfile -NonInteractive -EncodedCommand $encoded`;
    return ( undef, "PowerShell could not be started: $!" ) if $? == -1;
    return ( undef, 'PowerShell failed (exit status ' . ( $? >> 8 ) . ')' ) if $?;

    my %windows;
    foreach my $line (@lines) {
        $line =~ s/\s+\z//;
        next if $line eq '';
        my ( $windows_tz_name, @values ) = split /\t/, $line;
        next unless defined $windows_tz_name && $epochs{$windows_tz_name};

        if ( @values == 2 && $values[0] eq 'error' ) {
            $windows{$windows_tz_name} = ".NET: $values[1]";
        }
        elsif ( @values == @{ $epochs{$windows_tz_name} }
            && !grep { !/\A-?\d+(?:\.\d+)?\z/ } @values ) {
            $windows{$windows_tz_name} = \@values;
        }
        else {
            $windows{$windows_tz_name} = "unexpected output from PowerShell: $line";
        }
    }

    return \%windows;
}

# One line in every run, so that every report, passing or failing, shows the
# machine's real Windows build (Win32::GetOSName can report an older Windows,
# depending on the perl.exe), both time zone data releases, and whether the
# registry's time zones were checked against the mapping table, which the
# test count alone doesn't show.
sub report_environment {
    my ( $zone_count, $table_checks ) = @_;

    my ( $windows_release, $iana_release ) = tz_data_releases();
    my $zones = $zone_count == 1 ? '1 Windows time zone' : "$zone_count Windows time zones";
    my $checks
        = !$zone_count  ? 'no Windows time zones found in the registry'
        : $table_checks ? "$zones checked against the mapping table"
        : "$zones not checked against the mapping table"
            . ' (automated, release or author testing only)';

    diag(
        windows_build() . ', '
            . (
            defined $windows_release
            ? "Windows time zone data $windows_release"
            : 'Windows time zone data release unknown'
            )
            . ", IANA time zone data $iana_release; $checks"
    );
}

# The Windows build from the registry, e.g. "Windows build 26100.33828
# (Client)". Older Windows has no UBR (the update revision) or
# InstallationType.
sub windows_build {
    my $key = $Registry->Open(
        'LMachine/SOFTWARE/Microsoft/Windows NT/CurrentVersion/',
        { Access => Win32::TieRegistry::KEY_READ() }
    );
    my $build = $key && ( $key->{'/CurrentBuildNumber'} || $key->{'/CurrentBuild'} );
    return 'Windows build unknown' unless defined $build && length $build;

    my $ubr = $key->{'/UBR'};
    $build .= '.' . registry_dword($ubr) if defined $ubr;
    my $type = $key->{'/InstallationType'};
    $build .= " ($type)" if defined $type && length $type;

    return "Windows build $build";
}

# Windows' and IANA's time zone data releases, e.g. ( '2026f', '2026f' ).
# Windows' TzVersion registry value appears to follow IANA's release
# numbering: 0x07EA0006 is 2026, release 6, i.e. IANA 2026f. Older Windows
# has no TzVersion; then Windows' release is undef.
sub tz_data_releases {
    my $iana_release = DateTime::TimeZone->new( name => 'America/New_York' )->olson_version;
    my $tz_version = $WindowsTZKey ? $WindowsTZKey->{'/TzVersion'} : undef;
    return ( undef, $iana_release ) unless defined $tz_version;

    $tz_version = registry_dword( $tz_version );
    my $release = $tz_version & 0xFFFF;
    my $windows_release = ( $tz_version >> 16 )
        . ( $release >= 1 && $release <= 26 ? chr( ord('a') + $release - 1 ) : ".$release" );

    return ( $windows_release, $iana_release );
}

# When Windows and the IANA data used by DateTime::TimeZone are different
# releases, their offsets can legitimately differ (e.g. a Windows update that
# hasn't been installed yet), so mismatches are reported as TODO instead of
# failures. Without a TzVersion the releases cannot be compared, so
# mismatches are TODO too. Returns '' only when the releases match.
sub tz_data_version_difference {
    my ( $windows_release, $iana_release ) = tz_data_releases();

    return "Windows has no TzVersion, so its time zone data cannot be compared with IANA $iana_release"
        unless defined $windows_release;
    return '' if $windows_release eq $iana_release;
    return "Windows time zone data $windows_release differs from IANA $iana_release used by DateTime::TimeZone";
}

# Win32::TieRegistry returns REG_DWORD values as hex strings, e.g. "0x000007EB"
sub registry_dword {
    my $value = shift;

    return $value =~ /^0x/i ? hex $value : $value;
}

# A Windows time zone name as test names show it. The Windows 2008 Server case
# has binary data after a null, which would garble the test output.
sub shown_name {
    my $name = shift;

    return '(none)' unless defined $name;

    ( my $shown = $name ) =~ s/\0.*//s;
    $shown .= ' (with trailing data after a null)' if $shown ne $name;

    return $shown;
}

sub get_next_first_of_month {
    my $now = shift;
    my $month = shift;

    # Noon, so that a time zone changing at midnight on the 1st cannot make
    # the time invalid or ambiguous.
    my $dt = DateTime->new(
        time_zone => $now->time_zone(),
        year => $now->year(),
        month => $month,
        day => 1,
        hour => 12,
    );
    $dt->add( years => 1 ) if DateTime->compare( $dt, $now ) < 0;

    return $dt;
}

sub windows_tz_names {
    $WindowsTZKey = $Registry->Open(
        'LMachine/SOFTWARE/Microsoft/Windows NT/CurrentVersion/Time Zones/',
        { Access => Win32::TieRegistry::KEY_READ() }
    );

    $WindowsTZKey ||= $Registry->Open(
        'LMachine/SOFTWARE/Microsoft/Windows/CurrentVersion/Time Zones/',
        { Access => Win32::TieRegistry::KEY_READ() }
    );

    return unless $WindowsTZKey;

    return $WindowsTZKey->SubKeyNames();
}

sub test_windows_zone {
    my $windows_tz_name = shift;
    my $iana_name      = shift;
    # Windows time zones whose offsets are known to differ from IANA's, each
    # with the reason. Their offset checks are TODO. For example:
    #     'Morocco Standard Time' => 'Windows has no rule yet for Ramadan 2028',
    my %KnownBad = ();

    my $shown = shown_name( $windows_tz_name );

    # A mapped IANA time zone that the installed DateTime::TimeZone cannot
    # load is reported by report_unloadable().
    my $mapped = DateTime::TimeZone::Local::Win32->_WindowsToIANA( $windows_tz_name );
    my $tz = defined $mapped
        && DateTime::TimeZone->is_valid_name( $mapped )
        && DateTime::TimeZone->new( name => $mapped );
    $Unloadable{$shown} = $mapped if defined $mapped && !$tz;

    ok(
        defined $mapped,
        "$shown - in the table"
            . ( defined $mapped ? " (maps to '$mapped')" : '' )
    );

    if ( defined $iana_name ) {
        my $desc = "$shown was mapped to $iana_name";
        if ($tz) {
            is( $tz->name(), $iana_name, $desc );
        }
        else {
            is( $mapped, $iana_name, "$desc (table only)" );
        }
    }
    else {
        SKIP: {
            my $checks = $OffsetChecks{$windows_tz_name};
            my $count  = $checks ? scalar @{ $checks->{checks} } : 3;

            skip( "$shown - Windows offset matches IANA offset (author testing only)", $count )
                unless $ENV{'AUTHOR_TESTING'};
            skip( "Time Zone display for $shown not testable", $count )
                unless $tz && $checks;
            skip( "$shown - no Windows offsets from .NET", $count )
                if $DotNetFailed;

            my $known_bad = $KnownBad{$windows_tz_name};
            my $obsolete = defined $WindowsTZKey->{"${windows_tz_name}/IsObsolete"}
                && $WindowsTZKey->{"${windows_tz_name}/IsObsolete"} eq "0x00000001";
            skip( "$shown - deprecated by Microsoft", $count )
                if $obsolete && !defined $known_bad;

            unless ( $checks->{windows} ) {
                fail("$shown - .NET gives Windows' offsets");
                diag("$shown: $checks->{error}");
                skip( "$shown - no Windows offsets from .NET", $count - 1 );
            }

            foreach my $i ( 0 .. $#{ $checks->{checks} } ) {
                my ( $when, $dt ) = @{ $checks->{checks}[$i] };
                is_windows_offset(
                    $shown, $when,
                    $checks->{windows}[$i] / MINUTES_PER_HOUR,
                    $dt->offset() / SECONDS_PER_HOUR,
                    $known_bad,
                );
            }
        }
    }
}

# Compares one Windows offset with IANA's, in hours. A time zone in %KnownBad
# is TODO with its reason. Otherwise a mismatch is reported as TODO, not a
# failure, only when Windows and DateTime::TimeZone are using different
# releases of the time zone data; matching offsets are always plain passes.
sub is_windows_offset {
    my ( $windows_tz_name, $when, $windows_offset, $iana_offset, $known_bad ) = @_;

    local $TODO = $known_bad;
    if ( !defined $TODO && $TZDataDifference ne '' && $windows_offset != $iana_offset ) {
        $TODO = $TZDataDifference;
        push @{ $Excused{$windows_tz_name} },
            "$when: Windows $windows_offset, IANA $iana_offset";
    }

    is(
        $windows_offset, $iana_offset,
        "$windows_tz_name - Windows offset matches IANA offset for $when"
    );
}
