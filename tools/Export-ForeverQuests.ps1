#Requires -Version 5.1
<#
.SYNOPSIS
Exports every WoW: Forever quest grouped by zone and level to CSV and XLSX.

.DESCRIPTION
Builds a quest table for World of Warcraft: Forever and writes, to -OutputDirectory:

  quests.csv           one row per quest (id, name, category, zone, levels, side, classes, XP, status)
  zone-levels.csv      quest count and XP per zone and quest level
  zones.csv            per-zone overview: quest count, level span, total XP (and XP at your level)
  levels.csv           for every level 1-60, the zones ranked by number of full-XP quests
  forever-quests.xlsx  the four tables above as worksheets (no Excel module needed)

Sources:
  Questie  (default) Downloads the Questie Forever database layers from GitHub and merges them
           locally (base + generated delta + traces + fixes). Quest XP comes from Questie's QuestXP
           tables. Fast and not rate limited.
  Wowhead  Scrapes https://www.wowhead.com/forever/quests one zone page at a time. Wowhead blocks
           aggressive clients, so requests are paced (-DelaySeconds) and pages are cached.

Downloaded files are cached in -CacheDirectory; use -Refresh to download them again.

Pass the text exported in game by the KrustQuestExport addon with -CompletedFile to mark completed
quests, to exclude them from the "remaining" columns and to default -PlayerLevel, -Faction and -Class.

.PARAMETER Source
Questie (default) or Wowhead.

.PARAMETER OutputDirectory
Where the CSV and XLSX files are written. Defaults to .\output next to this script.

.PARAMETER CacheDirectory
Where downloaded source files are cached. Defaults to .\cache next to this script.

.PARAMETER Refresh
Ignore cached downloads and fetch everything again.

.PARAMETER PlayerLevel
Your character level. Adds XpAtLevel columns (quest XP scaled by the level difference) and the
"now" columns in zones.csv. Defaults to the level in -CompletedFile.

.PARAMETER Faction
Alliance or Horde. Keeps only quests available to that faction. Defaults to the faction in -CompletedFile.

.PARAMETER Class
Keeps only quests available to that class (for example Warrior). Defaults to the class in -CompletedFile.

.PARAMETER CompletedFile
Path to the text exported by the KrustQuestExport addon (or any text with quest IDs separated by commas).

.PARAMETER IncludeRepeatable
Count repeatable quests in the zone, level and XP summaries. They are always listed in quests.csv.

.PARAMETER Delimiter
CSV delimiter. Defaults to the list separator of the current culture so Excel opens the files directly.

.PARAMETER DelaySeconds
Seconds to wait between Wowhead requests. Defaults to 3.

.PARAMETER QuestieRef
Git branch, tag or commit of the Questie repositories to download. Defaults to master.

.EXAMPLE
.\Export-ForeverQuests.ps1

.EXAMPLE
.\Export-ForeverQuests.ps1 -CompletedFile .\krust-export.txt

.EXAMPLE
.\Export-ForeverQuests.ps1 -PlayerLevel 23 -Faction Alliance -Class Warrior

.EXAMPLE
.\Export-ForeverQuests.ps1 -Source Wowhead -DelaySeconds 5
#>
[CmdletBinding()]
param(
    [ValidateSet('Questie', 'Wowhead')]
    [string]$Source = 'Questie',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot 'output'),
    [string]$CacheDirectory = (Join-Path $PSScriptRoot 'cache'),
    [switch]$Refresh,
    [ValidateRange(0, 60)]
    [int]$PlayerLevel = 0,
    [ValidateSet('', 'Alliance', 'Horde')]
    [string]$Faction = '',
    [string]$Class = '',
    [string]$CompletedFile = '',
    [switch]$IncludeRepeatable,
    [string]$Delimiter = '',
    [double]$DelaySeconds = 3,
    [string]$QuestieRef = 'master'
)

$ErrorActionPreference = 'Stop'

$script:MaxLevel = 60
$script:QuestieDbRaw = 'https://raw.githubusercontent.com/Questie/QuestieDB/{0}/'
$script:QuestieRaw = 'https://raw.githubusercontent.com/Questie/Questie/{0}/'
$script:WowheadBase = 'https://www.wowhead.com/forever'
$script:WowheadUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'

# Forever ChrRaces bit masks (Questie raceKeys). Skyborne use bits 32/33.
$script:RaceMasks = [ordered]@{
    NONE = 0; HUMAN = 1; ORC = 2; DWARF = 4; NIGHT_ELF = 8; UNDEAD = 16; TAUREN = 32; GNOME = 64; TROLL = 128
    GOBLIN = 256; SKYBORNE_ALLIANCE = 4294967296; SKYBORNE_HORDE = 8589934592
}
$script:RaceMasks.ALL_ALLIANCE = 77 + 4294967296
$script:RaceMasks.ALL_HORDE = 178 + 8589934592
$script:ClassMasks = [ordered]@{
    NONE = 0; WARRIOR = 1; PALADIN = 2; HUNTER = 4; ROGUE = 8; PRIEST = 16; DEATHKNIGHT = 32; SHAMAN = 64
    MAGE = 128; WARLOCK = 256; MONK = 512; DRUID = 1024
}
$script:ClassMasks.ALL_CLASSES = 1 + 2 + 4 + 8 + 16 + 32 + 64 + 128 + 256 + 512 + 1024
# Plain hashtable on purpose: indexing an [ordered] dictionary with an integer is positional.
$script:ClassNames = @{
    1 = 'Warrior'; 2 = 'Paladin'; 4 = 'Hunter'; 8 = 'Rogue'; 16 = 'Priest'; 32 = 'Death Knight'; 64 = 'Shaman'
    128 = 'Mage'; 256 = 'Warlock'; 512 = 'Monk'; 1024 = 'Druid'
}
$script:QuestFlagRepeatable = 4096 + 32768 + 65536 # daily, weekly, monthly
# Legacy AreaTable ids that Questie's lookups only know under a newer id.
$script:ZoneAliases = @{ 19 = 1977 } # Zul'Gurub
# Categories that are not places you travel to for questing; excluded from the per-level zone ranking.
$script:NonZoneCategories = @('Class', 'Professions', 'Events', 'Battlegrounds', 'Other')

#region Embedded C# helpers (Lua table parser and balanced-bracket extraction)

$script:HelperSource = @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace KrustForever
{
    // An identifier expression the parser could not resolve, for example l10n.zoneLookup[0].
    public class LuaRef
    {
        public string Path;
        public LuaRef(string path) { Path = path; }
        public override string ToString() { return Path; }
    }

    public class LuaTable
    {
        public List<object> Keys = new List<object>();
        public Dictionary<object, object> Items = new Dictionary<object, object>();

        public static object NormalizeKey(object key)
        {
            if (key is int) return (long)(int)key;
            if (key is short) return (long)(short)key;
            if (key is byte) return (long)(byte)key;
            if (key is decimal) return (long)(decimal)key;
            if (key is double)
            {
                double d = (double)key;
                if (Math.Floor(d) == d) return (long)d;
            }
            return key;
        }

        public void Set(object key, object value)
        {
            key = NormalizeKey(key);
            if (!Items.ContainsKey(key)) Keys.Add(key);
            Items[key] = value;
        }

        public object Get(object key)
        {
            object value;
            if (Items.TryGetValue(NormalizeKey(key), out value)) return value;
            return null;
        }

        public bool Has(object key) { return Items.ContainsKey(NormalizeKey(key)); }
        public int Count { get { return Items.Count; } }
    }

    // Parses Lua table constructors as found in Questie data files: positional and keyed entries,
    // nested tables, strings, numbers, booleans, nil, comments, identifier paths resolved through a
    // symbol dictionary (for example "questKeys.name"), "+"/"-" arithmetic and function calls.
    public class LuaParser
    {
        private readonly string text;
        private int pos;
        private readonly Dictionary<string, object> symbols;
        public readonly HashSet<string> Unresolved = new HashSet<string>();

        public LuaParser(string text, Dictionary<string, object> symbols)
        {
            this.text = text;
            this.symbols = symbols != null ? symbols : new Dictionary<string, object>();
        }

        public int Position { get { return pos; } }

        // Index of the first '{' after marker, searching from startIndex; -1 when the marker is missing.
        public static int FindTableStart(string text, string marker, int startIndex)
        {
            int index = text.IndexOf(marker, startIndex, StringComparison.Ordinal);
            if (index < 0) return -1;
            return text.IndexOf('{', index + marker.Length);
        }

        public LuaTable ParseTableAt(int index)
        {
            pos = index;
            SkipTrivia();
            return ParseTable();
        }

        private Exception Error(string message)
        {
            int line = 1;
            for (int i = 0; i < pos && i < text.Length; i++) if (text[i] == '\n') line++;
            return new FormatException("Lua parse error at line " + line + ": " + message);
        }

        private void Expect(char expected)
        {
            if (pos >= text.Length || text[pos] != expected)
            {
                string found = pos < text.Length ? text[pos].ToString() : "end of input";
                throw Error("expected '" + expected + "' but found '" + found + "'");
            }
            pos++;
        }

        private static bool IsIdentStart(char c) { return char.IsLetter(c) || c == '_'; }
        private static bool IsIdentPart(char c) { return char.IsLetterOrDigit(c) || c == '_'; }

        private string ReadName()
        {
            int start = pos;
            while (pos < text.Length && IsIdentPart(text[pos])) pos++;
            if (start == pos) throw Error("expected a name");
            return text.Substring(start, pos - start);
        }

        private void SkipTrivia()
        {
            while (pos < text.Length)
            {
                char c = text[pos];
                if (c == ' ' || c == '\t' || c == '\r' || c == '\n') { pos++; continue; }
                if (c == '-' && pos + 1 < text.Length && text[pos + 1] == '-')
                {
                    pos += 2;
                    int level = LongBracketLevel(true);
                    if (level >= 0) { ReadLongBracket(level); continue; }
                    while (pos < text.Length && text[pos] != '\n') pos++;
                    continue;
                }
                break;
            }
        }

        // Level of a long bracket "[==[" at pos, or -1. Consumes the opener when consume is true.
        private int LongBracketLevel(bool consume)
        {
            if (pos >= text.Length || text[pos] != '[') return -1;
            int p = pos + 1, level = 0;
            while (p < text.Length && text[p] == '=') { level++; p++; }
            if (p < text.Length && text[p] == '[')
            {
                if (consume) pos = p + 1;
                return level;
            }
            return -1;
        }

        private string ReadLongBracket(int level)
        {
            string close = "]" + new string('=', level) + "]";
            int end = text.IndexOf(close, pos, StringComparison.Ordinal);
            if (end < 0) throw Error("unterminated long bracket");
            string body = text.Substring(pos, end - pos);
            pos = end + close.Length;
            if (body.StartsWith("\r\n")) body = body.Substring(2);
            else if (body.StartsWith("\n")) body = body.Substring(1);
            return body;
        }

        private bool NameFollowedByAssign()
        {
            int p = pos;
            while (p < text.Length && IsIdentPart(text[p])) p++;
            while (p < text.Length && (text[p] == ' ' || text[p] == '\t')) p++;
            return p + 1 < text.Length && text[p] == '=' && text[p + 1] != '=';
        }

        private LuaTable ParseTable()
        {
            if (pos >= text.Length || text[pos] != '{') throw Error("expected '{'");
            pos++;
            LuaTable table = new LuaTable();
            long nextIndex = 1;
            while (true)
            {
                SkipTrivia();
                if (pos >= text.Length) throw Error("unterminated table");
                char c = text[pos];
                if (c == '}') { pos++; break; }
                if (c == '[' && LongBracketLevel(false) < 0)
                {
                    pos++;
                    object key = ParseExpression();
                    SkipTrivia(); Expect(']'); SkipTrivia(); Expect('=');
                    object value = ParseExpression();
                    if (key != null && !(key is LuaRef) && value != null) table.Set(key, value);
                }
                else if (IsIdentStart(c) && NameFollowedByAssign())
                {
                    string name = ReadName();
                    SkipTrivia(); Expect('=');
                    object value = ParseExpression();
                    if (value != null) table.Set(name, value);
                }
                else
                {
                    object value = ParseExpression();
                    if (value != null) table.Set(nextIndex, value);
                    nextIndex++;
                }
                SkipTrivia();
                if (pos < text.Length && (text[pos] == ',' || text[pos] == ';')) { pos++; continue; }
                if (pos < text.Length && text[pos] == '}') { pos++; break; }
                throw Error("expected ',' or '}'");
            }
            return table;
        }

        private object ParseExpression()
        {
            object left = ParseUnary();
            while (true)
            {
                SkipTrivia();
                if (pos >= text.Length) break;
                char c = text[pos];
                bool comment = c == '-' && pos + 1 < text.Length && text[pos + 1] == '-';
                if ((c == '+' || c == '-') && !comment)
                {
                    pos++;
                    object right = ParseUnary();
                    left = Arithmetic(left, right, c);
                    continue;
                }
                if (c == '.' && pos + 1 < text.Length && text[pos + 1] == '.')
                {
                    pos += 2;
                    object right = ParseUnary();
                    left = Convert.ToString(left, CultureInfo.InvariantCulture) + Convert.ToString(right, CultureInfo.InvariantCulture);
                    continue;
                }
                break;
            }
            return left;
        }

        private object ParseUnary()
        {
            SkipTrivia();
            if (pos < text.Length && text[pos] == '-' && !(pos + 1 < text.Length && text[pos + 1] == '-'))
            {
                pos++;
                object operand = ParseUnary();
                return Arithmetic(0L, operand, '-');
            }
            return ParsePrimary();
        }

        private object Arithmetic(object left, object right, char op)
        {
            double a = ToNumber(left), b = ToNumber(right);
            return BoxNumber(op == '+' ? a + b : a - b);
        }

        private static double ToNumber(object value)
        {
            if (value == null) return 0;
            if (value is long) return (long)value;
            if (value is double) return (double)value;
            if (value is int) return (int)value;
            if (value is string)
            {
                double parsed;
                if (double.TryParse((string)value, NumberStyles.Float, CultureInfo.InvariantCulture, out parsed)) return parsed;
            }
            return 0;
        }

        private static object BoxNumber(double value)
        {
            if (Math.Floor(value) == value && Math.Abs(value) < 9e15) return (long)value;
            return value;
        }

        private object ParsePrimary()
        {
            SkipTrivia();
            if (pos >= text.Length) throw Error("unexpected end of input");
            char c = text[pos];
            if (c == '{') return ParseTable();
            if (c == '"' || c == '\'') return ParseString(c);
            if (c == '[')
            {
                int level = LongBracketLevel(true);
                if (level >= 0) return ReadLongBracket(level);
                throw Error("unexpected '['");
            }
            if (c == '(')
            {
                pos++;
                object inner = ParseExpression();
                SkipTrivia(); Expect(')');
                return inner;
            }
            if (char.IsDigit(c) || (c == '.' && pos + 1 < text.Length && char.IsDigit(text[pos + 1]))) return ParseNumber();
            if (IsIdentStart(c)) return ParseIdentifierExpression();
            throw Error("unexpected character '" + c + "'");
        }

        private object ParseNumber()
        {
            int start = pos;
            if (text[pos] == '0' && pos + 1 < text.Length && (text[pos + 1] == 'x' || text[pos + 1] == 'X'))
            {
                pos += 2;
                while (pos < text.Length && Uri.IsHexDigit(text[pos])) pos++;
                return Convert.ToInt64(text.Substring(start + 2, pos - start - 2), 16);
            }
            while (pos < text.Length && (char.IsDigit(text[pos]) || text[pos] == '.')) pos++;
            if (pos < text.Length && (text[pos] == 'e' || text[pos] == 'E'))
            {
                pos++;
                if (pos < text.Length && (text[pos] == '+' || text[pos] == '-')) pos++;
                while (pos < text.Length && char.IsDigit(text[pos])) pos++;
            }
            string token = text.Substring(start, pos - start);
            long integer;
            if (long.TryParse(token, NumberStyles.Integer, CultureInfo.InvariantCulture, out integer)) return integer;
            return double.Parse(token, NumberStyles.Float, CultureInfo.InvariantCulture);
        }

        private string ParseString(char quote)
        {
            pos++;
            StringBuilder sb = new StringBuilder();
            while (pos < text.Length)
            {
                char c = text[pos++];
                if (c == quote) return sb.ToString();
                if (c != '\\') { sb.Append(c); continue; }
                if (pos >= text.Length) break;
                char e = text[pos++];
                switch (e)
                {
                    case 'n': sb.Append('\n'); break;
                    case 't': sb.Append('\t'); break;
                    case 'r': sb.Append('\r'); break;
                    case 'a': sb.Append('\a'); break;
                    case 'b': sb.Append('\b'); break;
                    case 'f': sb.Append('\f'); break;
                    case 'v': sb.Append('\v'); break;
                    case 'x':
                        sb.Append((char)Convert.ToInt32(text.Substring(pos, 2), 16));
                        pos += 2;
                        break;
                    case 'z':
                        while (pos < text.Length && char.IsWhiteSpace(text[pos])) pos++;
                        break;
                    default:
                        if (char.IsDigit(e))
                        {
                            int code = e - '0', digits = 1;
                            while (digits < 3 && pos < text.Length && char.IsDigit(text[pos])) { code = code * 10 + (text[pos++] - '0'); digits++; }
                            sb.Append((char)code);
                        }
                        else sb.Append(e);
                        break;
                }
            }
            throw Error("unterminated string");
        }

        private static string FormatKey(object key)
        {
            if (key is string) return "\"" + key + "\"";
            if (key == null) return "nil";
            return Convert.ToString(key, CultureInfo.InvariantCulture);
        }

        private object ParseIdentifierExpression()
        {
            string name = ReadName();
            if (name == "nil") return null;
            if (name == "true") return true;
            if (name == "false") return false;
            StringBuilder path = new StringBuilder(name);
            bool called = false;
            while (true)
            {
                SkipTrivia();
                if (pos >= text.Length) break;
                char c = text[pos];
                if (c == '.' && !(pos + 1 < text.Length && text[pos + 1] == '.'))
                {
                    pos++; SkipTrivia();
                    path.Append('.').Append(ReadName());
                    continue;
                }
                if (c == ':')
                {
                    pos++; SkipTrivia();
                    path.Append(':').Append(ReadName());
                    continue;
                }
                if (c == '[' && LongBracketLevel(false) < 0)
                {
                    pos++;
                    object index = ParseExpression();
                    SkipTrivia(); Expect(']');
                    path.Append('[').Append(FormatKey(index)).Append(']');
                    continue;
                }
                if (c == '(')
                {
                    pos++;
                    SkipTrivia();
                    if (pos < text.Length && text[pos] != ')')
                    {
                        while (true)
                        {
                            ParseExpression();
                            SkipTrivia();
                            if (pos < text.Length && text[pos] == ',') { pos++; continue; }
                            break;
                        }
                    }
                    SkipTrivia(); Expect(')');
                    called = true;
                    path.Append("()");
                    continue;
                }
                break;
            }
            string key = path.ToString();
            object value;
            if (!called && symbols.TryGetValue(key, out value)) return value;
            if (!called) Unresolved.Add(key);
            return new LuaRef(key);
        }
    }

    public static class TextTools
    {
        // Returns the balanced {...} or [...] block that starts at the first bracket at or after index,
        // honouring JavaScript/JSON string literals. Returns null when no block is found.
        public static string ExtractBalanced(string text, int index)
        {
            while (index < text.Length && text[index] != '{' && text[index] != '[')
            {
                if (!char.IsWhiteSpace(text[index])) return null;
                index++;
            }
            if (index >= text.Length) return null;
            int depth = 0;
            char quote = '\0';
            for (int i = index; i < text.Length; i++)
            {
                char c = text[i];
                if (quote != '\0')
                {
                    if (c == '\\') { i++; continue; }
                    if (c == quote) quote = '\0';
                    continue;
                }
                if (c == '"' || c == '\'') { quote = c; continue; }
                if (c == '{' || c == '[') depth++;
                else if (c == '}' || c == ']')
                {
                    depth--;
                    if (depth == 0) return text.Substring(index, i - index + 1);
                }
            }
            return null;
        }
    }
}
'@

if (-not ([System.Management.Automation.PSTypeName]'KrustForever.LuaParser').Type) {
    Add-Type -TypeDefinition $script:HelperSource -Language CSharp
}

#endregion

#region Download and cache

function Get-CachedText {
    param(
        [Parameter(Mandatory)] [string]$Url,
        [Parameter(Mandatory)] [string]$CacheName,
        [switch]$Paced
    )
    $cachePath = Join-Path $CacheDirectory $CacheName
    if (-not $Refresh -and (Test-Path -LiteralPath $cachePath)) {
        return [System.IO.File]::ReadAllText($cachePath)
    }
    $cacheParent = Split-Path -Parent $cachePath
    if (-not (Test-Path -LiteralPath $cacheParent)) { New-Item -ItemType Directory -Path $cacheParent | Out-Null }

    $text = Invoke-Download -Url $Url -Paced:$Paced
    [System.IO.File]::WriteAllText($cachePath, $text, (New-Object System.Text.UTF8Encoding $false))
    return $text
}

function Invoke-Download {
    param([Parameter(Mandatory)] [string]$Url, [switch]$Paced)
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    }
    $headers = @{
        'User-Agent' = $script:WowheadUserAgent
        'Accept' = 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
        'Accept-Language' = 'en-US,en;q=0.9'
    }
    $attempts = 3
    for ($attempt = 1; $attempt -le $attempts; $attempt++) {
        if ($Paced) {
            $wait = $DelaySeconds * $attempt
            if ($script:LastPacedRequest) {
                $elapsed = ((Get-Date) - $script:LastPacedRequest).TotalSeconds
                if ($elapsed -lt $wait) { Start-Sleep -Milliseconds ([int](($wait - $elapsed) * 1000)) }
            }
            $script:LastPacedRequest = Get-Date
        }
        Write-Verbose "GET $Url (attempt $attempt)"
        try {
            $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -Headers $headers -TimeoutSec 90
            $content = $response.Content
            if ($content -is [byte[]]) { $content = [System.Text.Encoding]::UTF8.GetString($content) }
            return [string]$content
        } catch {
            $status = 0
            try { $status = [int]$_.Exception.Response.StatusCode } catch { }
            $retryable = $status -eq 403 -or $status -eq 429 -or $status -ge 500 -or $status -eq 0
            if ($attempt -eq $attempts -or -not $retryable) {
                $hint = ''
                if ($status -eq 403 -or $status -eq 429) {
                    $hint = ' Wowhead is rate limiting or blocking this client. Wait a while, raise -DelaySeconds, or use -Source Questie.'
                }
                throw "Download failed ($status) for $Url.$hint $($_.Exception.Message)"
            }
            Write-Warning "Download failed ($status) for $Url, retrying..."
            Start-Sleep -Seconds ([math]::Max(2, $DelaySeconds * 3 * $attempt))
        }
    }
}

#endregion

#region Quest records

function New-QuestRecord {
    param([int]$Id)
    [pscustomobject]@{
        QuestId = $Id
        Name = $null
        Category = $null
        Zone = $null
        ZoneId = $null
        QuestLevel = $null
        RequiredLevel = $null
        Side = 'Both'
        Classes = ''
        Repeatable = $false
        XP = $null
        Source = $Source
        RequiredRaces = 0
        RequiredClasses = 0
        QuestFlags = 0
        SpecialFlags = 0
    }
}

function Get-SideFromRaceMask {
    param([long]$Mask)
    if ($Mask -le 0) { return 'Both' }
    $alliance = ($Mask -band [long]$script:RaceMasks.ALL_ALLIANCE) -ne 0
    $horde = ($Mask -band [long]$script:RaceMasks.ALL_HORDE) -ne 0
    if ($alliance -and -not $horde) { return 'Alliance' }
    if ($horde -and -not $alliance) { return 'Horde' }
    return 'Both'
}

function Get-ClassNamesFromMask {
    param([long]$Mask)
    if ($Mask -le 0 -or ($Mask -band [long]$script:ClassMasks.ALL_CLASSES) -eq [long]$script:ClassMasks.ALL_CLASSES) { return '' }
    $names = foreach ($bit in ($script:ClassNames.Keys | Sort-Object)) { if (($Mask -band [long]$bit) -ne 0) { $script:ClassNames[[int]$bit] } }
    return (@($names) -join '/')
}

function ConvertTo-TitleCase {
    param([string]$Symbol)
    $words = $Symbol.ToLowerInvariant().Split('_') | Where-Object { $_ }
    return (($words | ForEach-Object { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) }) -join ' ')
}

#endregion

#region Questie source

function Add-LuaTableSymbols {
    param(
        [Parameter(Mandatory)] [System.Collections.Generic.Dictionary[string, object]]$Symbols,
        [Parameter(Mandatory)] [string]$Prefix,
        [Parameter(Mandatory)] [KrustForever.LuaTable]$Table
    )
    foreach ($key in $Table.Keys) {
        $value = $Table.Get($key)
        if ($key -is [string] -and ($value -is [long] -or $value -is [double])) { $Symbols["$Prefix.$key"] = $value }
    }
}

function Get-LuaTableFromText {
    param(
        [Parameter(Mandatory)] [string]$Text,
        [Parameter(Mandatory)] [string]$Marker,
        [int]$StartIndex = 0,
        [System.Collections.Generic.Dictionary[string, object]]$Symbols = $null,
        [string]$Description = 'table'
    )
    $start = [KrustForever.LuaParser]::FindTableStart($Text, $Marker, $StartIndex)
    if ($start -lt 0) { throw "Could not find '$Marker' while looking for the $Description. The upstream file format may have changed." }
    $parser = New-Object KrustForever.LuaParser($Text, $Symbols)
    $table = $parser.ParseTableAt($start)
    foreach ($symbol in $parser.Unresolved) {
        if ($symbol -notmatch '^(l10n|maelstromZones|Questie|factionIDs|profKeys|specKeys|questKeys\.\w+_(add|remove))') {
            Write-Verbose "Unresolved Lua symbol in ${Description}: $symbol"
        }
    }
    return $table
}

function Get-QuestieCorrectionTable {
    param([string]$Text, [System.Collections.Generic.Dictionary[string, object]]$Symbols, [string]$Description)
    $loadIndex = $Text.IndexOf(':Load()')
    if ($loadIndex -lt 0) { throw "Could not find the Load() function in $Description." }
    return Get-LuaTableFromText -Text $Text -Marker 'return' -StartIndex $loadIndex -Symbols $Symbols -Description $Description
}

function Get-QuestieZoneInfo {
    param([string]$ZonesText, [string]$CategoriesText, [KrustForever.LuaTable]$ZoneIdTable)
    $names = New-Object 'System.Collections.Generic.Dictionary[int, string]'
    $categories = New-Object 'System.Collections.Generic.Dictionary[int, string]'

    $continents = Get-LuaTableFromText -Text $ZonesText -Marker 'l10n.continentLookup =' -Description 'continent lookup'
    $zoneLookup = Get-LuaTableFromText -Text $ZonesText -Marker 'l10n.zoneLookup =' -Description 'zone lookup'
    $categoryLookup = Get-LuaTableFromText -Text $ZonesText -Marker 'l10n.zoneCategoryLookup =' -Description 'zone category lookup'
    $questCategories = Get-LuaTableFromText -Text $CategoriesText -Marker 'l10n.questCategoryLookup =' -Description 'quest category lookup'

    foreach ($categoryKey in $categoryLookup.Keys) {
        $categoryName = [string]$continents.Get($categoryKey)
        $zones = $categoryLookup.Get($categoryKey)
        if ($zones -is [KrustForever.LuaRef] -and $zones.Path -match '^l10n\.zoneLookup\[(\d+)\]$') {
            $zones = $zoneLookup.Get([long]$Matches[1])
        }
        if ($zones -isnot [KrustForever.LuaTable]) { continue }
        foreach ($zoneId in $zones.Keys) {
            $id = [int]$zoneId
            if (-not $names.ContainsKey($id)) { $names[$id] = [string]$zones.Get($zoneId) }
            if (-not $categories.ContainsKey($id) -and $categoryName) { $categories[$id] = $categoryName }
        }
    }
    foreach ($mapId in $zoneLookup.Keys) {
        $zones = $zoneLookup.Get($mapId)
        if ($zones -isnot [KrustForever.LuaTable]) { continue }
        $mapCategory = switch ([int]$mapId) { 0 { 'Eastern Kingdoms' } 1 { 'Kalimdor' } default { 'Instances' } }
        foreach ($zoneId in $zones.Keys) {
            $id = [int]$zoneId
            if (-not $names.ContainsKey($id)) { $names[$id] = [string]$zones.Get($zoneId) }
            if (-not $categories.ContainsKey($id)) { $categories[$id] = $mapCategory }
        }
    }
    foreach ($sortId in $questCategories.Keys) {
        $id = [int]$sortId
        if (-not $names.ContainsKey($id)) { $names[$id] = [string]$questCategories.Get($sortId) }
        if (-not $categories.ContainsKey($id)) { $categories[$id] = 'Other' }
    }
    foreach ($symbol in $ZoneIdTable.Keys) {
        $value = $ZoneIdTable.Get($symbol)
        if ($symbol -isnot [string] -or $value -isnot [long]) { continue }
        $id = [int]$value
        if (-not $names.ContainsKey($id)) { $names[$id] = ConvertTo-TitleCase $symbol }
    }
    return @{ Names = $names; Categories = $categories }
}

function Get-QuestieQuests {
    $dbRaw = $script:QuestieDbRaw -f $QuestieRef
    $questieRaw = $script:QuestieRaw -f $QuestieRef
    $prefix = "questie/$QuestieRef"
    Write-Host "Downloading Questie Forever data ($QuestieRef)..."
    $baseText = Get-CachedText -Url ($dbRaw + 'data/Forever/foreverQuestDB.lua') -CacheName "$prefix/foreverQuestDB.lua"
    $generatedText = Get-CachedText -Url ($dbRaw + 'src/corrections/Forever/generated/foreverBaseQuest.lua') -CacheName "$prefix/foreverBaseQuest.lua"
    $tracesText = Get-CachedText -Url ($dbRaw + 'src/corrections/Forever/traces/foreverQuestTraces.lua') -CacheName "$prefix/foreverQuestTraces.lua"
    $fixesText = Get-CachedText -Url ($dbRaw + 'src/corrections/Forever/foreverQuestFixes.lua') -CacheName "$prefix/foreverQuestFixes.lua"
    $enumZonesText = Get-CachedText -Url ($dbRaw + 'src/corrections/enum/zones.lua') -CacheName "$prefix/enum-zones.lua"
    $enumQuestsText = Get-CachedText -Url ($dbRaw + 'src/corrections/enum/quests.lua') -CacheName "$prefix/enum-quests.lua"
    $xpClassicText = Get-CachedText -Url ($dbRaw + 'support/Forever/QuestXP/xpDB-classic.lua') -CacheName "$prefix/xpDB-classic.lua"
    $xpTracesText = Get-CachedText -Url ($dbRaw + 'support/Forever/QuestXP/xpDB-traces.lua') -CacheName "$prefix/xpDB-traces.lua"
    $lookupZonesText = Get-CachedText -Url ($questieRaw + 'Localization/lookups/lookupZones.lua') -CacheName "$prefix/lookupZones.lua"
    $lookupCategoriesText = Get-CachedText -Url ($questieRaw + 'Localization/lookups/lookupQuestCategories.lua') -CacheName "$prefix/lookupQuestCategories.lua"

    Write-Host 'Parsing Questie data...'
    $symbols = New-Object 'System.Collections.Generic.Dictionary[string, object]'
    foreach ($match in [regex]::Matches($baseText, "(?m)^\s*\['(\w+)'\]\s*=\s*(\d+)")) {
        $symbols['questKeys.' + $match.Groups[1].Value] = [long]$match.Groups[2].Value
    }
    if (-not $symbols.ContainsKey('questKeys.zoneOrSort')) { throw 'Could not read QuestieDB.questKeys from foreverQuestDB.lua.' }
    $zoneIdTable = Get-LuaTableFromText -Text $enumZonesText -Marker 'constants.zoneIDs =' -Description 'zoneIDs enum'
    Add-LuaTableSymbols -Symbols $symbols -Prefix 'zoneIDs' -Table $zoneIdTable
    foreach ($enum in 'sortKeys', 'questFlags', 'specialFlags') {
        Add-LuaTableSymbols -Symbols $symbols -Prefix $enum -Table (Get-LuaTableFromText -Text $enumQuestsText -Marker "constants.$enum =" -Description "$enum enum")
    }
    foreach ($key in $script:RaceMasks.Keys) { $symbols["raceIDs.$key"] = [long]$script:RaceMasks[$key] }
    foreach ($key in $script:ClassMasks.Keys) { $symbols["classIDs.$key"] = [long]$script:ClassMasks[$key] }

    $fields = [ordered]@{
        Name = [int]$symbols['questKeys.name']
        RequiredLevel = [int]$symbols['questKeys.requiredLevel']
        QuestLevel = [int]$symbols['questKeys.questLevel']
        RequiredRaces = [int]$symbols['questKeys.requiredRaces']
        RequiredClasses = [int]$symbols['questKeys.requiredClasses']
        ZoneId = [int]$symbols['questKeys.zoneOrSort']
        QuestFlags = [int]$symbols['questKeys.questFlags']
        SpecialFlags = [int]$symbols['questKeys.specialFlags']
    }

    $quests = New-Object 'System.Collections.Generic.Dictionary[int, object]'
    $baseTable = Get-LuaTableFromText -Text $baseText -Marker 'QuestieDB.questData = [[return' -Symbols $symbols -Description 'base quest data'
    $layers = @(
        @{ Table = $baseTable; Name = 'base' },
        @{ Table = (Get-QuestieCorrectionTable -Text $generatedText -Symbols $symbols -Description 'generated delta-base'); Name = 'generated' },
        @{ Table = (Get-QuestieCorrectionTable -Text $tracesText -Symbols $symbols -Description 'trace corrections'); Name = 'traces' },
        @{ Table = (Get-QuestieCorrectionTable -Text $fixesText -Symbols $symbols -Description 'authored fixes'); Name = 'fixes' }
    )
    foreach ($layer in $layers) {
        $applied = 0
        foreach ($key in $layer.Table.Keys) {
            $entry = $layer.Table.Get($key)
            if ($key -isnot [long] -or $entry -isnot [KrustForever.LuaTable]) { continue }
            $id = [int]$key
            if (-not $quests.ContainsKey($id)) { $quests[$id] = New-QuestRecord -Id $id }
            $quest = $quests[$id]
            foreach ($field in $fields.Keys) {
                if ($entry.Has($fields[$field])) { $quest.$field = $entry.Get($fields[$field]) }
            }
            $applied++
        }
        Write-Verbose "Applied $applied quest entries from the $($layer.Name) layer."
    }

    $xp = New-Object 'System.Collections.Generic.Dictionary[int, int]'
    foreach ($text in $xpClassicText, $xpTracesText) {
        foreach ($match in [regex]::Matches($text, '(?m)^\s*(?:QuestXP\.db)?\[(\d+)\]\s*=\s*\{\s*-?\d+\s*,\s*(\d+)\s*\}')) {
            $xp[[int]$match.Groups[1].Value] = [int]$match.Groups[2].Value
        }
    }

    $zoneInfo = Get-QuestieZoneInfo -ZonesText $lookupZonesText -CategoriesText $lookupCategoriesText -ZoneIdTable $zoneIdTable
    $result = New-Object System.Collections.Generic.List[object]
    $unnamed = 0
    foreach ($quest in $quests.Values) {
        if (-not $quest.Name) { $unnamed++; continue }
        $zoneId = 0
        if ($quest.ZoneId -is [long] -or $quest.ZoneId -is [double]) { $zoneId = [int]$quest.ZoneId }
        if ($script:ZoneAliases.ContainsKey($zoneId)) { $zoneId = [int]$script:ZoneAliases[$zoneId] }
        $quest.ZoneId = $zoneId
        if ($zoneInfo.Names.ContainsKey($zoneId)) { $quest.Zone = $zoneInfo.Names[$zoneId] } else { $quest.Zone = if ($zoneId -eq 0) { 'Unknown' } else { "Zone $zoneId" } }
        if ($zoneInfo.Categories.ContainsKey($zoneId)) { $quest.Category = $zoneInfo.Categories[$zoneId] } else { $quest.Category = 'Other' }
        $quest.QuestLevel = if ($quest.QuestLevel -ne $null) { [int]$quest.QuestLevel } else { 0 }
        $quest.RequiredLevel = if ($quest.RequiredLevel -ne $null) { [int]$quest.RequiredLevel } else { 0 }
        $raceMask = if ($quest.RequiredRaces -ne $null) { [long]$quest.RequiredRaces } else { 0 }
        $classMask = if ($quest.RequiredClasses -ne $null) { [long]$quest.RequiredClasses } else { 0 }
        $questFlags = if ($quest.QuestFlags -ne $null) { [long]$quest.QuestFlags } else { 0 }
        $specialFlags = if ($quest.SpecialFlags -ne $null) { [long]$quest.SpecialFlags } else { 0 }
        $quest.RequiredRaces = $raceMask
        $quest.RequiredClasses = $classMask
        $quest.QuestFlags = $questFlags
        $quest.SpecialFlags = $specialFlags
        $quest.Side = Get-SideFromRaceMask -Mask $raceMask
        $quest.Classes = Get-ClassNamesFromMask -Mask $classMask
        $quest.Repeatable = (($specialFlags -band 1) -ne 0) -or (($questFlags -band $script:QuestFlagRepeatable) -ne 0)
        if ($xp.ContainsKey($quest.QuestId)) { $quest.XP = $xp[$quest.QuestId] }
        $result.Add($quest)
    }
    if ($unnamed -gt 0) { Write-Verbose "Skipped $unnamed correction entries without a quest name." }
    return $result
}

#endregion

#region Wowhead source

function Get-WowheadZoneTree {
    param([Parameter(Mandatory)] [string]$Html)
    $marker = 'Filter.init('
    $index = $Html.IndexOf($marker)
    if ($index -lt 0) { throw 'Wowhead quest page did not contain the zone filter tree (Filter.init). The page may be a bot challenge; try again later or use -Source Questie.' }
    $json = [KrustForever.TextTools]::ExtractBalanced($Html, $index + $marker.Length)
    if (-not $json) { throw 'Could not extract the Wowhead zone filter tree.' }
    $tree = ConvertFrom-Json $json
    $zones = New-Object System.Collections.Generic.List[object]
    foreach ($top in @($tree.categories)) {
        if (-not $top) { continue }
        $topUrl = [string]$top.url
        $topName = [System.Net.WebUtility]::HtmlDecode([string]$top.name)
        $stack = New-Object System.Collections.Stack
        foreach ($child in @($top.categories)) { if ($child) { $stack.Push($child) } }
        while ($stack.Count -gt 0) {
            $node = $stack.Pop()
            $children = @($node.categories)
            if ($children.Count -gt 0 -and $children[0]) {
                foreach ($child in $children) { if ($child) { $stack.Push($child) } }
                continue
            }
            if (-not $node.url -or -not $topUrl) { continue }
            $zones.Add([pscustomobject]@{
                Continent = $topName
                ContinentSlug = $topUrl
                Slug = [string]$node.url
                ZoneId = [int]$node.id
                Name = [System.Net.WebUtility]::HtmlDecode([string]$node.name)
            })
        }
    }
    return $zones
}

function ConvertFrom-WowheadListview {
    param([Parameter(Mandatory)] [string]$Html)
    $templateIndex = $Html.IndexOf("template: 'quest'")
    if ($templateIndex -lt 0) { $templateIndex = $Html.IndexOf('template: "quest"') }
    if ($templateIndex -lt 0) { $templateIndex = $Html.IndexOf('new Listview(') }
    if ($templateIndex -lt 0) { return [pscustomobject]@{ Rows = @(); Truncated = $false; Found = $false } }
    $listviewIndex = $Html.LastIndexOf('new Listview(', $templateIndex)
    if ($listviewIndex -lt 0) { $listviewIndex = $templateIndex }
    $dataIndex = $Html.IndexOf('data:', $templateIndex)
    if ($dataIndex -lt 0) { throw 'Wowhead quest listview had no data array.' }
    $json = [KrustForever.TextTools]::ExtractBalanced($Html, $dataIndex + 5)
    if (-not $json) { throw 'Could not extract the Wowhead quest listview data array.' }
    $rows = @(ConvertFrom-Json $json)
    $options = $Html.Substring($listviewIndex, $dataIndex - $listviewIndex)
    return [pscustomobject]@{ Rows = $rows; Truncated = ($options -match '_truncated'); Found = $true }
}

function ConvertFrom-WowheadRow {
    param([Parameter(Mandatory)] $Row, [string]$Zone, [string]$Category, [int]$ZoneId)
    $quest = New-QuestRecord -Id ([int]$Row.id)
    $quest.Name = [System.Net.WebUtility]::HtmlDecode([string]$Row.name)
    $quest.Zone = $Zone
    $quest.Category = $Category
    $quest.ZoneId = $ZoneId
    $quest.QuestLevel = if ($Row.level -ne $null) { [int]$Row.level } else { 0 }
    $quest.RequiredLevel = if ($Row.reqlevel -ne $null) { [int]$Row.reqlevel } else { 0 }
    $quest.Side = switch ([int]$Row.side) { 1 { 'Alliance' } 2 { 'Horde' } default { 'Both' } }
    if ($Row.reqclass -ne $null) {
        $quest.RequiredClasses = [long]$Row.reqclass
        $quest.Classes = Get-ClassNamesFromMask -Mask $quest.RequiredClasses
    }
    if ($Row.xp -ne $null -and [string]$Row.xp -ne '') { $quest.XP = [int]$Row.xp }
    return $quest
}

function Get-WowheadQuests {
    Write-Host "Downloading Wowhead zone list ($script:WowheadBase/quests)..."
    $landing = Get-CachedText -Url "$script:WowheadBase/quests" -CacheName 'wowhead/quests.html' -Paced
    $zones = Get-WowheadZoneTree -Html $landing
    if ($zones.Count -eq 0) { throw 'Wowhead zone tree was empty.' }
    Write-Host "Found $($zones.Count) zone listings. Fetching with a $DelaySeconds s pause between requests..."

    $seen = New-Object 'System.Collections.Generic.HashSet[int]'
    $result = New-Object System.Collections.Generic.List[object]
    $duplicates = 0
    $index = 0
    foreach ($zone in $zones) {
        $index++
        $url = "$script:WowheadBase/quests/$($zone.ContinentSlug)/$($zone.Slug)"
        Write-Progress -Activity 'Fetching Wowhead quest listings' -Status "$($zone.Continent) / $($zone.Name)" -PercentComplete (100 * $index / $zones.Count)
        $html = Get-CachedText -Url $url -CacheName "wowhead/quests-$($zone.ContinentSlug)-$($zone.Slug).html" -Paced
        $listview = ConvertFrom-WowheadListview -Html $html
        if (-not $listview.Found) { Write-Warning "No quest list found on $url"; continue }
        if ($listview.Truncated) { Write-Warning "Wowhead truncated the quest list for $($zone.Name); some quests are missing." }
        foreach ($row in $listview.Rows) {
            if (-not $seen.Add([int]$row.id)) { $duplicates++; continue }
            $result.Add((ConvertFrom-WowheadRow -Row $row -Zone $zone.Name -Category $zone.Continent -ZoneId $zone.ZoneId))
        }
    }
    Write-Progress -Activity 'Fetching Wowhead quest listings' -Completed
    if ($duplicates -gt 0) { Write-Verbose "Skipped $duplicates quests listed under more than one zone." }
    return $result
}

#endregion

#region Completed quests, XP scaling and filters

function Read-CompletedFile {
    param([Parameter(Mandatory)] [string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Completed file not found: $Path" }
    $info = @{
        Completed = New-Object 'System.Collections.Generic.HashSet[int]'
        Active = New-Object 'System.Collections.Generic.HashSet[int]'
        Level = 0; Faction = ''; Class = ''; Character = ''
    }
    $sawKeys = $false
    foreach ($rawLine in [System.IO.File]::ReadAllLines($Path)) {
        $line = $rawLine.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        $separator = $line.IndexOf('=')
        if ($separator -lt 1) { continue }
        $sawKeys = $true
        $key = $line.Substring(0, $separator).Trim().ToLowerInvariant()
        $value = $line.Substring($separator + 1).Trim()
        switch ($key) {
            'completed' { foreach ($m in [regex]::Matches($value, '\d+')) { [void]$info.Completed.Add([int]$m.Value) } }
            'active' { foreach ($m in [regex]::Matches($value, '\d+')) { [void]$info.Active.Add([int]$m.Value) } }
            'level' { $info.Level = [int]$value }
            'faction' { $info.Faction = $value }
            'class' { $info.Class = $value }
            'character' { $info.Character = $value }
        }
    }
    if (-not $sawKeys) {
        foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($Path), '\d+')) { [void]$info.Completed.Add([int]$m.Value) }
    }
    return $info
}

function Get-ScaledQuestXp {
    param([int]$BaseXp, [int]$QuestLevel, [int]$PlayerLevel)
    if ($BaseXp -le 0 -or $PlayerLevel -le 0) { return 0 }
    if ($QuestLevel -le 0) { $QuestLevel = $PlayerLevel }
    # 100% up to quest level + 5, then 80/60/40/20% and finally 10%. Reduced rewards are rounded the way the game does.
    $factor = 2 * ($QuestLevel - $PlayerLevel) + 20
    if ($factor -ge 10) { return $BaseXp }
    if ($factor -lt 1) { $factor = 1 }
    $xp = [math]::Floor($factor * $BaseXp / 10)
    if ($xp -le 100) { return [int](5 * [math]::Floor(($xp + 2) / 5)) }
    if ($xp -le 500) { return [int](10 * [math]::Floor(($xp + 5) / 10)) }
    if ($xp -le 1000) { return [int](25 * [math]::Floor(($xp + 12) / 25)) }
    return [int](50 * [math]::Floor(($xp + 25) / 50))
}

function Test-QuestGivesFullXp {
    param([int]$QuestLevel, [int]$PlayerLevel)
    if ($QuestLevel -le 0) { return $true }
    return $PlayerLevel -le $QuestLevel + 5
}

function Select-Quests {
    param(
        [Parameter(Mandatory)] $Quests,
        [string]$Faction,
        [string]$Class,
        $Completed
    )
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($quest in $Quests) {
        if ($Faction -and $quest.Side -ne 'Both' -and $quest.Side -ne $Faction) { continue }
        if ($Class -and $quest.Classes -and (($quest.Classes -split '/') -notcontains $Class)) { continue }
        $status = ''
        if ($Completed) {
            if ($Completed.Completed.Contains($quest.QuestId)) { $status = 'Completed' }
            elseif ($Completed.Active.Contains($quest.QuestId)) { $status = 'Active' }
        }
        $quest | Add-Member -NotePropertyName Status -NotePropertyValue $status -Force
        $xpAtLevel = $null
        if ($PlayerLevel -gt 0 -and $quest.XP -ne $null) { $xpAtLevel = Get-ScaledQuestXp -BaseXp $quest.XP -QuestLevel $quest.QuestLevel -PlayerLevel $PlayerLevel }
        $quest | Add-Member -NotePropertyName XpAtLevel -NotePropertyValue $xpAtLevel -Force
        $result.Add($quest)
    }
    return $result
}

#endregion

#region Summaries

function Get-Median {
    param([int[]]$Values)
    if (-not $Values -or $Values.Count -eq 0) { return 0 }
    $sorted = $Values | Sort-Object
    $middle = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { return $sorted[$middle] }
    return [int][math]::Round(($sorted[$middle - 1] + $sorted[$middle]) / 2)
}

function Measure-Xp {
    param($Quests)
    $sum = 0
    $known = 0
    foreach ($quest in $Quests) { if ($quest.XP -ne $null) { $sum += $quest.XP; $known++ } }
    return @{ Sum = $sum; Known = $known }
}

function Get-ZoneLevelSummary {
    param([Parameter(Mandatory)] $Quests, [int]$PlayerLevel)
    $rows = foreach ($group in ($Quests | Group-Object Category, Zone, QuestLevel)) {
        $first = $group.Group[0]
        $remaining = @($group.Group | Where-Object { $_.Status -ne 'Completed' })
        $xp = Measure-Xp $group.Group
        $row = [ordered]@{
            Category = $first.Category
            Zone = $first.Zone
            QuestLevel = $first.QuestLevel
            Quests = $group.Count
            Completed = $group.Count - $remaining.Count
            Remaining = $remaining.Count
            XP = $xp.Sum
            QuestsWithXp = $xp.Known
            RemainingXP = (Measure-Xp $remaining).Sum
        }
        if ($PlayerLevel -gt 0) {
            $available = @($remaining | Where-Object { $_.RequiredLevel -le $PlayerLevel })
            $row.AvailableNow = $available.Count
            $row.XpNow = [int]($available | ForEach-Object { if ($_.XpAtLevel) { $_.XpAtLevel } else { 0 } } | Measure-Object -Sum).Sum
        }
        [pscustomobject]$row
    }
    return @($rows | Sort-Object Category, Zone, QuestLevel)
}

function Get-ZoneSummary {
    param([Parameter(Mandatory)] $Quests, [int]$PlayerLevel)
    $rows = foreach ($group in ($Quests | Group-Object Category, Zone)) {
        $first = $group.Group[0]
        $levels = [int[]]@($group.Group | ForEach-Object { $_.QuestLevel })
        $remaining = @($group.Group | Where-Object { $_.Status -ne 'Completed' })
        $xp = Measure-Xp $group.Group
        $row = [ordered]@{
            Category = $first.Category
            Zone = $first.Zone
            Quests = $group.Count
            MinLevel = [int]($levels | Measure-Object -Minimum).Minimum
            MedianLevel = Get-Median $levels
            MaxLevel = [int]($levels | Measure-Object -Maximum).Maximum
            MinRequiredLevel = [int]($group.Group | ForEach-Object { $_.RequiredLevel } | Measure-Object -Minimum).Minimum
            Completed = $group.Count - $remaining.Count
            Remaining = $remaining.Count
            XP = $xp.Sum
            QuestsWithXp = $xp.Known
            RemainingXP = (Measure-Xp $remaining).Sum
        }
        if ($PlayerLevel -gt 0) {
            $available = @($remaining | Where-Object { $_.RequiredLevel -le $PlayerLevel })
            $row.AvailableNow = $available.Count
            $row.FullXpNow = @($available | Where-Object { Test-QuestGivesFullXp -QuestLevel $_.QuestLevel -PlayerLevel $PlayerLevel }).Count
            $row.XpNow = [int]($available | ForEach-Object { if ($_.XpAtLevel) { $_.XpAtLevel } else { 0 } } | Measure-Object -Sum).Sum
        }
        [pscustomobject]$row
    }
    return @($rows | Sort-Object Category, MedianLevel, MinLevel, Zone)
}

function Get-LevelSummary {
    param([Parameter(Mandatory)] $Quests)
    $remaining = @($Quests | Where-Object { $_.Status -ne 'Completed' -and $script:NonZoneCategories -notcontains $_.Category })
    $rows = New-Object System.Collections.Generic.List[object]
    for ($level = 1; $level -le $script:MaxLevel; $level++) {
        $suitable = $remaining | Where-Object { $_.RequiredLevel -le $level -and (Test-QuestGivesFullXp -QuestLevel $_.QuestLevel -PlayerLevel $level) }
        $groups = $suitable | Group-Object Category, Zone | Sort-Object @{ Expression = 'Count'; Descending = $true }, Name
        $rank = 0
        foreach ($group in $groups) {
            $rank++
            $first = $group.Group[0]
            $rows.Add([pscustomobject]@{
                Level = $level
                Rank = $rank
                Category = $first.Category
                Zone = $first.Zone
                Quests = $group.Count
                XP = (Measure-Xp $group.Group).Sum
            })
        }
    }
    return $rows.ToArray()
}

#endregion

#region Output writers

function Write-CsvTable {
    param([Parameter(Mandatory)] [string]$Path, $Rows, [string]$Delimiter)
    $rows = @($Rows)
    if ($rows.Count -eq 0) {
        [System.IO.File]::WriteAllText($Path, '', (New-Object System.Text.UTF8Encoding $true))
        return
    }
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Delimiter $Delimiter -Encoding utf8BOM
    } else {
        $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Delimiter $Delimiter -Encoding UTF8
    }
}

function ConvertTo-XmlText {
    param([string]$Value)
    return [System.Security.SecurityElement]::Escape($Value)
}

function ConvertTo-ColumnName {
    param([int]$Index)
    $name = ''
    while ($Index -gt 0) {
        $Index--
        $name = [char](65 + ($Index % 26)) + $name
        $Index = [int][math]::Floor($Index / 26)
    }
    return $name
}

function New-WorksheetXml {
    param($Rows)
    $rows = @($Rows)
    $sb = New-Object System.Text.StringBuilder
    $columns = @()
    if ($rows.Count -gt 0) { $columns = @($rows[0].PSObject.Properties | ForEach-Object { $_.Name }) }
    $columnCount = [math]::Max(1, $columns.Count)
    $lastColumn = ConvertTo-ColumnName $columnCount
    $lastRow = $rows.Count + 1
    [void]$sb.Append('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
    [void]$sb.Append('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">')
    [void]$sb.Append("<dimension ref=`"A1:$lastColumn$lastRow`"/>")
    [void]$sb.Append('<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>')
    [void]$sb.Append('<sheetFormatPr defaultRowHeight="15"/>')
    if ($columns.Count -gt 0) {
        [void]$sb.Append('<cols>')
        for ($c = 0; $c -lt $columns.Count; $c++) {
            $width = [math]::Max(8, [math]::Min(60, $columns[$c].Length + 4))
            foreach ($row in $rows) {
                $value = $row.($columns[$c])
                if ($value -ne $null) { $width = [math]::Max($width, [math]::Min(60, ([string]$value).Length + 2)) }
            }
            [void]$sb.Append("<col min=`"$($c + 1)`" max=`"$($c + 1)`" width=`"$width`" customWidth=`"1`"/>")
        }
        [void]$sb.Append('</cols>')
    }
    [void]$sb.Append('<sheetData>')
    [void]$sb.Append('<row r="1">')
    for ($c = 0; $c -lt $columns.Count; $c++) {
        $ref = (ConvertTo-ColumnName ($c + 1)) + '1'
        [void]$sb.Append("<c r=`"$ref`" s=`"1`" t=`"inlineStr`"><is><t>$(ConvertTo-XmlText $columns[$c])</t></is></c>")
    }
    [void]$sb.Append('</row>')
    $r = 1
    foreach ($row in $rows) {
        $r++
        [void]$sb.Append("<row r=`"$r`">")
        for ($c = 0; $c -lt $columns.Count; $c++) {
            $value = $row.($columns[$c])
            if ($value -eq $null -or ($value -is [string] -and $value -eq '')) { continue }
            $ref = (ConvertTo-ColumnName ($c + 1)) + $r
            if ($value -is [bool]) {
                [void]$sb.Append("<c r=`"$ref`" t=`"b`"><v>$([int]$value)</v></c>")
            } elseif ($value -is [int] -or $value -is [long] -or $value -is [double] -or $value -is [decimal] -or $value -is [int16] -or $value -is [byte]) {
                [void]$sb.Append("<c r=`"$ref`"><v>$(([double]$value).ToString([System.Globalization.CultureInfo]::InvariantCulture))</v></c>")
            } else {
                [void]$sb.Append("<c r=`"$ref`" t=`"inlineStr`"><is><t xml:space=`"preserve`">$(ConvertTo-XmlText ([string]$value))</t></is></c>")
            }
        }
        [void]$sb.Append('</row>')
    }
    [void]$sb.Append('</sheetData>')
    if ($columns.Count -gt 0) { [void]$sb.Append("<autoFilter ref=`"A1:$lastColumn$lastRow`"/>") }
    [void]$sb.Append('</worksheet>')
    return $sb.ToString()
}

function Write-XlsxWorkbook {
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [System.Collections.Specialized.OrderedDictionary]$Sheets
    )
    Add-Type -AssemblyName System.IO.Compression | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $encoding = New-Object System.Text.UTF8Encoding $false
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $add = {
                param($name, $content)
                $entry = $zip.CreateEntry($name, [System.IO.Compression.CompressionLevel]::Optimal)
                $writer = New-Object System.IO.StreamWriter($entry.Open(), $encoding)
                try { $writer.Write($content) } finally { $writer.Dispose() }
            }
            $names = @($Sheets.Keys)
            $contentTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
            for ($i = 1; $i -le $names.Count; $i++) {
                $contentTypes += "<Override PartName=`"/xl/worksheets/sheet$i.xml`" ContentType=`"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml`"/>"
            }
            $contentTypes += '</Types>'
            & $add '[Content_Types].xml' $contentTypes
            & $add '_rels/.rels' '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'

            $workbook = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>'
            $definedNames = ''
            $rels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            for ($i = 1; $i -le $names.Count; $i++) {
                $sheetName = ConvertTo-XmlText ($names[$i - 1])
                $workbook += "<sheet name=`"$sheetName`" sheetId=`"$i`" r:id=`"rId$i`"/>"
                $rows = @($Sheets[$names[$i - 1]])
                if ($rows.Count -gt 0) {
                    $lastColumn = ConvertTo-ColumnName (@($rows[0].PSObject.Properties).Count)
                    $definedNames += "<definedName name=`"_xlnm._FilterDatabase`" localSheetId=`"$($i - 1)`" hidden=`"1`">'$sheetName'!`$A`$1:`$$lastColumn`$$($rows.Count + 1)</definedName>"
                }
                $rels += "<Relationship Id=`"rId$i`" Type=`"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet`" Target=`"worksheets/sheet$i.xml`"/>"
            }
            $workbook += '</sheets>'
            if ($definedNames) { $workbook += "<definedNames>$definedNames</definedNames>" }
            $workbook += '</workbook>'
            $rels += "<Relationship Id=`"rId$($names.Count + 1)`" Type=`"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles`" Target=`"styles.xml`"/></Relationships>"
            & $add 'xl/workbook.xml' $workbook
            & $add 'xl/_rels/workbook.xml.rels' $rels
            & $add 'xl/styles.xml' '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>'
            for ($i = 1; $i -le $names.Count; $i++) {
                & $add "xl/worksheets/sheet$i.xml" (New-WorksheetXml -Rows $Sheets[$names[$i - 1]])
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
}

#endregion

#region Main

function Invoke-Main {
    if (-not $Delimiter) { $script:Delimiter = (Get-Culture).TextInfo.ListSeparator }
    if (-not $script:Delimiter) { $script:Delimiter = ',' }
    $completed = $null
    if ($CompletedFile) {
        $completed = Read-CompletedFile -Path $CompletedFile
        if ($PlayerLevel -le 0 -and $completed.Level -gt 0) { $script:PlayerLevel = $completed.Level }
        if (-not $Faction -and $completed.Faction -in 'Alliance', 'Horde') { $script:Faction = $completed.Faction }
        if (-not $Class -and $completed.Class) { $script:Class = $completed.Class }
        Write-Host "Loaded $($completed.Completed.Count) completed and $($completed.Active.Count) active quest IDs from $CompletedFile$(if ($completed.Character) { " ($($completed.Character))" })."
    }
    if ($Class) {
        $validClass = $script:ClassNames.Values | Where-Object { $_ -ieq $Class -or ($_ -replace ' ', '') -ieq $Class }
        if (-not $validClass) { throw "Unknown class '$Class'. Use one of: $($script:ClassNames.Values -join ', ')." }
        $script:Class = $validClass | Select-Object -First 1
    }

    $allQuests = if ($Source -eq 'Wowhead') { Get-WowheadQuests } else { Get-QuestieQuests }
    Write-Host "Loaded $($allQuests.Count) quests from $Source."

    $quests = Select-Quests -Quests $allQuests -Faction $Faction -Class $Class -Completed $completed
    $filters = @()
    if ($Faction) { $filters += "faction $Faction" }
    if ($Class) { $filters += "class $Class" }
    if ($PlayerLevel -gt 0) { $filters += "level $PlayerLevel" }
    if ($filters.Count -gt 0) { Write-Host "Filters: $($filters -join ', ') -> $($quests.Count) quests." }

    $summaryQuests = if ($IncludeRepeatable) { $quests } else { @($quests | Where-Object { -not $_.Repeatable }) }
    $zoneLevels = Get-ZoneLevelSummary -Quests $summaryQuests -PlayerLevel $PlayerLevel
    $zones = Get-ZoneSummary -Quests $summaryQuests -PlayerLevel $PlayerLevel
    $levels = Get-LevelSummary -Quests $summaryQuests

    $questColumns = @('QuestId', 'Name', 'Category', 'Zone', 'QuestLevel', 'RequiredLevel', 'Side', 'Classes', 'Repeatable', 'XP')
    if ($PlayerLevel -gt 0) { $questColumns += 'XpAtLevel' }
    if ($completed) { $questColumns += 'Status' }
    $questRows = @($quests | Sort-Object Category, Zone, QuestLevel, Name | Select-Object $questColumns)

    if (-not (Test-Path -LiteralPath $OutputDirectory)) { New-Item -ItemType Directory -Path $OutputDirectory | Out-Null }
    Write-CsvTable -Path (Join-Path $OutputDirectory 'quests.csv') -Rows $questRows -Delimiter $script:Delimiter
    Write-CsvTable -Path (Join-Path $OutputDirectory 'zone-levels.csv') -Rows $zoneLevels -Delimiter $script:Delimiter
    Write-CsvTable -Path (Join-Path $OutputDirectory 'zones.csv') -Rows $zones -Delimiter $script:Delimiter
    Write-CsvTable -Path (Join-Path $OutputDirectory 'levels.csv') -Rows $levels -Delimiter $script:Delimiter
    $sheets = [ordered]@{ 'Zones' = $zones; 'Zone levels' = $zoneLevels; 'Levels' = $levels; 'Quests' = $questRows }
    Write-XlsxWorkbook -Path (Join-Path $OutputDirectory 'forever-quests.xlsx') -Sheets $sheets

    Write-Host "Wrote $($questRows.Count) quests in $($zones.Count) zones to $OutputDirectory"
    if ($PlayerLevel -gt 0) {
        Write-Host ''
        Write-Host "Best zones for level ${PlayerLevel} (quests you can pick up now that still give full XP):"
        $zones | Where-Object { $_.FullXpNow -gt 0 -and $script:NonZoneCategories -notcontains $_.Category } | Sort-Object @{ Expression = 'FullXpNow'; Descending = $true } | Select-Object -First 10 |
            Format-Table Category, Zone, MinLevel, MedianLevel, MaxLevel, AvailableNow, FullXpNow, XpNow -AutoSize | Out-String | Write-Host
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-Main }

#endregion
