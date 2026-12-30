. "$PSScriptRoot\Machine.ps1"

function Get-GuestPin {
    $pin=[string](Get-RouterMachine).GuestCertificateSha256
    if ($pin -cnotmatch '\A[A-F0-9]{64}\z' -or $pin -eq ('0' * 64)) {
        throw 'A verified guest certificate SHA-256 fingerprint is required for LAN changes.'
    }
    return $pin
}

function Initialize-GuestApi {
    $null=Get-GuestPin
    if ('OpenWrtHostRouter.GuestApi' -as [type]) { return }
    $source = @'
using System;
using System.Collections;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using Json = System.Collections.Generic.Dictionary<string,object>;

namespace OpenWrtHostRouter {
    public sealed class GuestApi {
        readonly string fingerprint;
        public GuestApi(string sha256) {
            if (String.IsNullOrEmpty(sha256) || sha256.Length != 64 || sha256 == new string('0', 64))
                throw new ArgumentException("Missing or invalid pinned guest certificate fingerprint.");
            foreach (char c in sha256) {
                if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F')))
                    throw new ArgumentException("Expected SHA-256 in uppercase hexadecimal.");
            }
            fingerprint = sha256;
        }
        const int Deadline = 4500;
        const int BodyLimit = 262144;
        readonly string Group = "GuestApi-" + Guid.NewGuid().ToString("N");

        static void Require(bool ok) {
            if (!ok) throw new InvalidOperationException("Guest validation failed.");
        }

        static void CheckIp(string ip) {
            IPAddress address;
            if (!IPAddress.TryParse(ip, out address) ||
                address.AddressFamily != AddressFamily.InterNetwork || address.ToString() != ip)
                throw new ArgumentException("Expected a private IPv4 address.");
            byte[] b = address.GetAddressBytes();
            Require(b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
                (b[0] == 192 && b[1] == 168));
        }

        static void CheckToken(string token) {
            Require(token != null && token.Length == 32 && token != new string('0', 32));
            foreach (char ch in token) Require(Uri.IsHexDigit(ch));
        }

        bool Pinned(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
            if (certificate == null || String.IsNullOrEmpty(fingerprint)) return false;
            using (var sha = SHA256.Create()) {
                byte[] digest = sha.ComputeHash(certificate.GetRawCertData());
                return BitConverter.ToString(digest).Replace("-", "") == fingerprint;
            }
        }

        Json Post(string ip, byte[] payload) {
            try {
                CheckIp(ip);
                Require(!String.IsNullOrEmpty(fingerprint) && fingerprint.Length == 64);
                var req = (HttpWebRequest)WebRequest.Create("https://" + ip + "/ubus");
                req.Method = "POST";
                req.Proxy = null;
                req.AllowAutoRedirect = false;
                req.UseDefaultCredentials = false;
                req.AllowWriteStreamBuffering = false;
                req.KeepAlive = false;
                req.ConnectionGroupName = Group;
                req.ServerCertificateValidationCallback = Pinned;
                req.Timeout = req.ReadWriteTimeout = Deadline;
                req.ContentType = "application/json";
                req.Accept = "application/json";
                req.ContentLength = payload.Length;
                using (var limit = new CancellationTokenSource(Deadline))
                using (limit.Token.Register(req.Abort)) {
                    using (Stream output = req.GetRequestStream())
                        output.Write(payload, 0, payload.Length);
                    using (var response = (HttpWebResponse)req.GetResponse()) {
                        Require(response.StatusCode == HttpStatusCode.OK && response.ContentLength <= BodyLimit);
                        using (Stream input = response.GetResponseStream()) {
                            byte[] body = new byte[BodyLimit + 1];
                            try {
                                int count = 0, read;
                                while ((read = input.Read(body, count, body.Length - count)) > 0) {
                                    count += read;
                                    Require(count <= BodyLimit);
                                }
                                var parser = new JavaScriptSerializer { MaxJsonLength = BodyLimit, RecursionLimit = 32 };
                                var reply = parser.DeserializeObject(new UTF8Encoding(false, true).GetString(body, 0, count)) as Json;
                                Require(reply != null && !reply.ContainsKey("error") &&
                                    (reply["jsonrpc"] as string) == "2.0" && Equals(reply["id"], 1));
                                var result = reply["result"] as IList;
                                Require(result != null && (result.Count == 1 || result.Count == 2) && Equals(result[0], 0));
                                if (result.Count == 1) return new Json();
                                var data = result[1] as Json;
                                Require(data != null);
                                return data;
                            } finally { Array.Clear(body, 0, body.Length); }
                        }
                    }
                }
            } catch (WebException ex) {
                if (ex.Response != null) ex.Response.Close();
                throw new InvalidOperationException("Guest HTTPS request failed.");
            } catch {
                // Parser and transport exceptions must not expose RPC bodies or session data.
                throw new InvalidOperationException("Guest RPC response could not be verified.");
            } finally {
                Array.Clear(payload, 0, payload.Length);
            }
        }

        Json Call(string ip, string token, string service, string method, Json args) {
            CheckToken(token);
            var message = new Json {
                { "jsonrpc", "2.0" }, { "id", 1 }, { "method", "call" },
                { "params", new object[] { token, service, method, args } }
            };
            return Post(ip, Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(message)));
        }

        public string Login(string ip, SecureString password) {
            CheckIp(ip);
            Require(password != null && password.Length > 0);
            // Encode directly from the temporary BSTR. No managed password string is created.
            byte[] prefix = Encoding.ASCII.GetBytes("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"call\",\"params\":[\"" +
                new string('0', 32) + "\",\"session\",\"login\",{\"username\":\"root\",\"timeout\":300,\"password\":\"");
            byte[] suffix = Encoding.ASCII.GetBytes("\"}]}");
            const string hex = "0123456789ABCDEF";
            using (SecureString copy = password.Copy()) {
                copy.MakeReadOnly();
                int n = copy.Length;
                byte[] payload = new byte[prefix.Length + n * 6 + suffix.Length];
                try {
                    Buffer.BlockCopy(prefix, 0, payload, 0, prefix.Length);
                    int offset = prefix.Length;
                    IntPtr secret = Marshal.SecureStringToBSTR(copy);
                    try {
                        for (int i = 0; i < n; i++) {
                            int ch = Marshal.ReadInt16(secret, i * 2) & 0xffff;
                            payload[offset++] = (byte)'\\';
                            payload[offset++] = (byte)'u';
                            for (int shift = 12; shift >= 0; shift -= 4)
                                payload[offset++] = (byte)hex[(ch >> shift) & 15];
                        }
                    } finally { Marshal.ZeroFreeBSTR(secret); }
                    Buffer.BlockCopy(suffix, 0, payload, offset, suffix.Length);
                    var result = Post(ip, payload);
                    string token = result["ubus_rpc_session"] as string;
                    CheckToken(token);
                    return token;
                } finally { Array.Clear(payload, 0, payload.Length); }
            }
        }

        string ReadLan(string ip, string token, out bool isList) {
            var result = Call(ip, token, "uci", "get", new Json { { "config", "network" }, { "section", "lan" } });
            var values = result["values"] as Json;
            Require(values != null && (values["proto"] as string) == "static" && (values["device"] as string) == "br-lan");
            Require(!values.ContainsKey(".type") || (values[".type"] as string) == "interface");
            object raw = values["ipaddr"];
            var entries = raw as IList;
            isList = entries != null;
            if (isList) {
                Require(entries.Count == 1);
                raw = entries[0];
            }
            string cidr = raw as string;
            Require(cidr != null && cidr.EndsWith("/24", StringComparison.Ordinal));
            CheckIp(cidr.Substring(0, cidr.Length - 3));
            return cidr;
        }

        public string GetLan(string ip, string token) {
            bool isList;
            return ReadLan(ip, token, out isList);
        }

        void CheckChanges(string ip, string token, bool staged) {
            // No package filter: apply acts on the entire session's pending changes.
            object raw = Call(ip, token, "uci", "changes", new Json())["changes"];
            var packages = raw as Json;
            if (!staged) {
                Require((packages != null && packages.Count == 0) || (raw is IList && ((IList)raw).Count == 0));
                return;
            }
            Require(packages != null && packages.Count == 1 && packages.ContainsKey("network"));
            var changes = packages["network"] as IList;
            Require(changes != null && changes.Count != 0);
            foreach (object item in changes) {
                var row = item as IList;
                Require(row != null && row.Count >= 3 && (row[1] as string) == "lan" &&
                    (row[2] as string) == "ipaddr");
                switch (row[0] as string) {
                    case "set": case "remove": case "list-add": case "list-del":
                        break;
                    default: throw new InvalidOperationException("Unexpected UCI operation.");
                }
            }
        }

        public void SetLan(string ip, string token, string target) {
            CheckIp(ip);
            CheckIp(target);
            byte last = IPAddress.Parse(target).GetAddressBytes()[3];
            Require(target != ip && last != 0 && last != 255);
            bool isList;
            Require(ReadLan(ip, token, out isList) == ip + "/24");
            CheckChanges(ip, token, false);
            string cidr = target + "/24";
            object value = isList ? (object)new string[] { cidr } : cidr;
            Call(ip, token, "uci", "set", new Json {
                { "config", "network" }, { "section", "lan" }, { "values", new Json { { "ipaddr", value } } }
            });
            bool afterList;
            Require(ReadLan(ip, token, out afterList) == cidr && isList == afterList);
            CheckChanges(ip, token, true);
            Call(ip, token, "uci", "apply", new Json { { "rollback", true }, { "timeout", 150 } });
        }

        public void Confirm(string ip, string token) {
            Call(ip, token, "uci", "confirm", new Json());
        }

        public void Rollback(string ip, string token) {
            Call(ip, token, "uci", "rollback", new Json());
        }

        public void Close(string ip, string token) {
            // The HTTP ubus gateway supplies ubus_rpc_session from the authenticated call.
            Call(ip, token, "session", "destroy", new Json());
        }
    }
}
'@
    Add-Type -TypeDefinition $source -Language CSharp -ReferencedAssemblies @('System.dll', 'System.Core.dll', 'System.Web.Extensions.dll') -ErrorAction Stop
}

function Get-GuestClient {
    Initialize-GuestApi
    return [OpenWrtHostRouter.GuestApi]::new((Get-GuestPin))
}

function New-GuestSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][System.Security.SecureString]$Password
    )
    $client=Get-GuestClient
    try { return $client.Login($Ip, $Password) }
    catch { throw 'Unable to establish a verified guest session.' }
}

function Get-GuestLan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][string]$Token
    )
    $client=Get-GuestClient
    try { return $client.GetLan($Ip, $Token) }
    catch { throw 'Unable to verify the static guest LAN on br-lan.' }
}

function Set-GuestLan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][string]$Token,
        [Parameter(Mandatory=$true)][string]$Target
    )
    $client=Get-GuestClient
    try { $client.SetLan($Ip, $Token, $Target) }
    catch { throw 'Guest LAN change failed or is unverified. Check for pending changes and verify rollback.' }
}

function Confirm-GuestLan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][string]$Token
    )
    $client=Get-GuestClient
    try { $client.Confirm($Ip, $Token) }
    catch { throw 'Guest LAN confirmation failed or is unverified.' }
}

function Undo-GuestLan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][string]$Token
    )
    $client=Get-GuestClient
    try { $client.Rollback($Ip, $Token) }
    catch { throw 'Guest LAN rollback failed or is unverified.' }
}

function Close-GuestSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$Ip,
        [Parameter(Mandatory=$true)][string]$Token
    )
    $client=Get-GuestClient
    try { $client.Close($Ip, $Token) }
    catch { throw 'Guest session closure failed or is unverified.' }
}
