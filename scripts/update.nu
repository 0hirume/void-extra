const PACKAGES = [
    {name: zen-browser, repository: zen-browser/desktop, channel: stable}
    {name: mitos-nightly, repository: mitos-editor/mitos, channel: nightly}
]

def field [key: string]: string -> string {
    lines | parse --regex ('^' + $key + '=(?<value>.*)$') | get value | first
}

def assign [key: string, value: string]: string -> string {
    lines | each {|line|
        if ($line | str starts-with $"($key)=") { $"($key)=($value)" } else { $line }
    } | str join "\n"
}

def releases []: string -> list<record> {
    let repository = $in

    gh api $"repos/($repository)/releases?per_page=30" | from json | where not $it.draft
}

def latest [package: record, current: string]: nothing -> record {
    let releases = $package.repository | releases

    if $package.channel == stable {
        {
            version: (
                $releases
                | where not $it.prerelease
                | first
                | get tag_name
            )
        }
    } else {
        let tag = $releases | where tag_name =~ ^nightly- | first | get tag_name
        let parts = $tag | parse --regex '^nightly-(?<date>\d{4}-\d{2}-\d{2})-(?<commit>[0-9a-f]+)$' | first
        let prefix = $current | split row . | first 3 | str join .

        {
            version: $"($prefix).($parts.date | str replace --all - '')"
            _date: $parts.date
            _commit: $parts.commit
        }
    }
}

def checksum [text: string, values: record]: nothing -> string {
    let template = $text | field distfiles | str trim --char '"'

    let url = $values | transpose key value | reduce --fold $template {|row, url|
        $url | str replace --all ('${' + $row.key + '}') $row.value
    }

    http get --raw $url | hash sha256
}

def propose []: record -> nothing {
    let change = $in
    let branch = $"update/($change.name)"
    let title = $"chore\(packages): update ($change.name) to ($change.version)"

    let identity = [
        '-c'
        'user.name=github-actions[bot]'
        '-c'
        'user.email=41898282+github-actions[bot]@users.noreply.github.com'
    ]

    git fetch origin main
    git checkout -B $branch origin/main
    $"($change.text)\n" | save --force $"srcpkgs/($change.name)/template"
    git add $"srcpkgs/($change.name)/template"
    git ...$identity commit --message $title
    git push --force origin $branch

    let existing = gh pr list --head $branch --state open --json number | from json

    if ($existing | is-empty) {
        gh pr create --head $branch --base main --title $title --body $"Automated update of ($change.name)."
    } else {
        gh pr edit ($existing | first | get number) --title $title
    }

    git checkout --detach origin/main
}

def main [
    --dry-run # print the planned updates without changing anything
]: nothing -> nothing {
    for package in $PACKAGES {
        let text = open --raw $"srcpkgs/($package.name)/template" | str trim --right
        let current = $text | field version
        let found = latest $package $current
        let known = $found | columns | each {|key| $text | field $key }

        if ($found | values) == $known {
            print $"($package.name): ($current) is current"
            continue
        }

        let changed = $found | transpose key value | reduce --fold $text {|row, text|
            $text | assign $row.key $row.value
        } | assign revision 1

        let updated = $changed | assign checksum (checksum $changed $found)

        print $"($package.name): ($current) -> ($found.version)"

        if not $dry_run {
            {name: $package.name, version: $found.version, text: $updated} | propose
        }
    }
}
