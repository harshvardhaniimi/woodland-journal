-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Checked HTTPS for the feeds page and Are.na notes: the same rules as the
-- Goodreads refresh (certificate must name the host, no proxy, size and time
-- limits), with the caller deciding which addresses are allowed.
local M = {}

-- An https address of a plain shape: a dotted host name, an optional path and
-- query, no user, port, fragment, spaces or control characters.
function M.wellFormed(url)
    return type(url) == "string" and #url <= 1024
        and url:match("^https://[%w%-]+%.[%w%-%.]*%a/[%w%-%._~/%%?=&:@!$'()*+,;]*$") ~= nil
        and not url:find("..", 9, true)
        -- A name, not a number in disguise: the last label is letters only,
        -- and no label is written as a hexadecimal number.
        and url:match("^https://[^/]*%.(%a%a+)/") ~= nil
        and not url:match("^https://[^/]*%f[%w]0[xX]%x")
end

function M.host(url)
    return type(url) == "string" and (url:match("^https://([%w%-%.]+)/") or ""):lower() or ""
end

-- LuaSec verifies the certificate chain but not that the certificate names
-- the host; this connection checks the name after the handshake.
-- limits ({ deadline, bytes, reads }) bounds everything the server sends,
-- headers included: each read checks the clock, counts what arrived and
-- refuses a single piece larger than what is left.
local function checkedConnection(params, limits)
    local matches = require("woodland_journal/goodreads").certificateMatches
    local create = require("ssl.https").tcp(params)
    return function()
        local conn = create()
        local connect = conn.connect
        function conn:connect(host, port)
            local r, err = connect(self, host, port)
            if not r then return r, err end
            local cert = self.sock.getpeercertificate and self.sock:getpeercertificate()
            if not (cert and matches(cert, host)) then
                self.sock:close()
                return nil, "The certificate is not for " .. tostring(host)
            end
            local receive = self.receive
            function self:receive(pattern, prefix)
                limits.reads = limits.reads - 1
                if os.time() > limits.deadline then return nil, "The server took too long" end
                if limits.reads < 0 or limits.bytes < 0 then return nil, "Response too large" end
                if type(pattern) == "number" and pattern > limits.bytes then return nil, "Response too large" end
                local data, why, partial = receive(self, pattern, prefix)
                limits.bytes = limits.bytes - #(data or partial or "")
                return data, why, partial
            end
            return r
        end
        return conn
    end
end

-- One request. o: url, allowed (function(url) -> boolean), maxbytes, method,
-- headers, body, seconds. Returns the status code and the response body.
-- A GET follows up to three redirects that stay on allowed addresses; any
-- other method follows none, so a body or token is never sent elsewhere.
function M.request(o)
    local http, socketutil, ltn12 = require("socket.http"), require("socketutil"), require("ltn12")
    -- Through a proxy the certificate check would see the proxy, not the host.
    assert(not http.PROXY, "This does not work through a proxy")
    local deadline = os.time() + (o.seconds or 30)
    local maxbytes = o.maxbytes or 1024 * 1024
    -- One budget for the whole request, redirects included: the body limit
    -- plus room for headers, and a ceiling on the number of reads.
    local limits = { deadline=deadline, bytes=maxbytes + 256 * 1024, reads=20000 }
    local create = checkedConnection({ verify="peer", cafile="data/ca-bundle.crt" }, limits)
    local method = o.method or "GET"
    local url = o.url
    for _ = 1, 4 do
        assert(M.wellFormed(url) and o.allowed(url), "Unexpected address")
        local parts, total = {}, 0
        local headers = { ["User-Agent"]=socketutil.USER_AGENT }
        for k, v in pairs(o.headers or {}) do headers[k] = v end
        if o.body then headers["Content-Length"] = tostring(#o.body) end
        socketutil:set_timeout(10, 30)
        local ok, result, code, response_headers = pcall(http.request, {
            url=url, method=method, create=create, redirect=false, headers=headers,
            source=o.body and ltn12.source.string(o.body) or nil,
            sink=function(chunk)
                if chunk then
                    total = total + #chunk
                    if total > maxbytes then return nil, "Response too large" end
                    if os.time() > deadline then return nil, "The server took too long" end
                    parts[#parts+1] = chunk
                end
                return 1
            end,
        })
        socketutil:reset_timeout()
        if not ok then error("Connection failed: " .. tostring(result)) end
        if not result then error("Connection failed: " .. tostring(code)) end
        code = tonumber(code)
        local location = method == "GET" and (code == 301 or code == 302 or code == 303 or code == 307 or code == 308)
            and type(response_headers) == "table" and response_headers.location
        if type(location) ~= "string" then return code, table.concat(parts) end
        url = require("socket.url").absolute(url, location)
    end
    error("Too many redirects")
end

return M
