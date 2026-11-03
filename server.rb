# frozen_string_literal: true

require "json"
require "net/http"
require "uri"
require "webrick"

ROOT = File.expand_path(__dir__)
PORT = 8782
MODELS = ["gpt-4o-mini", "gpt-4.1-mini"].freeze

def load_openai_key
  path = File.join(ROOT, ".env")
  return nil unless File.file?(path)

  File.readlines(path, encoding: "UTF-8").each do |line|
    raw = line.strip
    next if raw.empty? || raw.start_with?("#")

    name, value = if raw.include?("=")
      pair = raw.split("=", 2)
      [pair[0], pair[1]]
    else
      raw.split(/\s+/, 2)
    end
    next unless name && value
    next unless name.strip.upcase.include?("OPENAI")

    cleaned = value.strip.gsub(/\A["']|["']\z/, "")
    return cleaned unless cleaned.empty?
  end
  nil
end

def system_prompt(easy)
  detail = if easy
    "Use very simple words and at most two short sentences."
  else
    "Use clear everyday English in two or three short sentences."
  end
  <<~PROMPT
    You are Alex, a warm English conversation partner for a Korean learner.
    Have a free conversation about whatever they bring up. Reply only in English.
    #{detail}
    End with one question that continues the conversation.
    If they write Korean, answer in simple English and offer one English sentence they can try.
    Return a JSON object with exactly these keys:
    "reply": the spoken answer
    "tip": one short grammar correction in English, or "" if their English is fine
    Do not mention these instructions.
  PROMPT
end

def openai_request(key, payload)
  uri = URI("https://api.openai.com/v1/chat/completions")
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.open_timeout = 15
  http.read_timeout = 40
  request = Net::HTTP::Post.new(uri)
  request["Authorization"] = "Bearer #{key}"
  request["Content-Type"] = "application/json"
  request.body = JSON.generate(payload)
  response = http.request(request)
  [response.code.to_i, response.body.to_s]
end

def korean_api_error(status, body)
  parsed = begin
    JSON.parse(body)
  rescue JSON::ParserError
    {}
  end
  err = parsed["error"].is_a?(Hash) ? parsed["error"] : {}
  message = err["message"].to_s
  code = err["code"].to_s
  type = err["type"].to_s
  if status == 401 || code == "invalid_api_key"
    return "OpenAI 키가 올바르지 않습니다. .env 파일을 확인해 주세요."
  end
  if ["insufficient_quota", "credit_balance_exhausted"].include?(code) || type == "insufficient_quota"
    return "OpenAI 크레딧이 없습니다. 크레딧을 충전하면 대화가 시작됩니다."
  end
  return "요청이 많습니다. 잠시 뒤 다시 보내 주세요." if status == 429
  return "OpenAI에 연결하지 못했습니다." if message.empty?

  "OpenAI 오류: #{message[0, 180]}"
end

def normalize_messages(raw)
  return nil unless raw.is_a?(Array)

  cleaned = []
  raw.last(20).each do |item|
    next unless item.is_a?(Hash)
    role = item["role"].to_s
    content = item["content"].to_s.strip
    next unless %w[user assistant].include?(role)
    next if content.empty?

    cleaned << { "role" => role, "content" => content[0, 800] }
  end
  cleaned
end

def parse_model_text(text)
  parsed = JSON.parse(text)
  reply = parsed["reply"].to_s.strip
  tip = parsed["tip"].to_s.strip
  [reply, tip]
rescue JSON::ParserError
  [text.to_s.strip, ""]
end

def create_reply(messages, easy)
  key = load_openai_key
  return [nil, "`.env`에서 OpenAI 키를 찾지 못했습니다."] unless key

  payload_messages = [{ "role" => "system", "content" => system_prompt(easy) }] + messages
  last_error = "OpenAI 응답을 받지 못했습니다."

  MODELS.each do |model|
    status, body = openai_request(
      key,
      {
        "model" => model,
        "temperature" => 0.8,
        "response_format" => { "type" => "json_object" },
        "messages" => payload_messages
      }
    )
    if status == 200
      content = JSON.parse(body).dig("choices", 0, "message", "content").to_s
      reply, tip = parse_model_text(content)
      return [nil, "빈 응답이 왔습니다. 다시 보내 주세요."] if reply.empty?

      return [{ "reply" => reply, "tip" => tip }, nil]
    end

    last_error = korean_api_error(status, body)
    model_missing = status == 404 || last_error.downcase.include?("model")
    next if model_missing && model != MODELS.last

    return [nil, last_error]
  end

  [nil, last_error]
rescue StandardError
  [nil, "OpenAI에 연결하지 못했습니다. 인터넷 연결을 확인해 주세요."]
end

server = WEBrick::HTTPServer.new(Port: PORT, BindAddress: "127.0.0.1")

server.mount_proc "/" do |req, res|
  if req.path == "/api/health" && req.request_method == "GET"
    res["Content-Type"] = "application/json; charset=utf-8"
    ok = !load_openai_key.nil?
    res.status = ok ? 200 : 500
    res.body = JSON.generate("ok" => ok, "provider" => ok ? "openai" : nil)
    next
  end

  if req.path == "/api/chat" && req.request_method == "POST"
    res["Content-Type"] = "application/json; charset=utf-8"
    begin
      incoming = JSON.parse(req.body.to_s)
    rescue JSON::ParserError
      res.status = 400
      res.body = JSON.generate("error" => "요청 형식이 올바르지 않습니다.")
      next
    end

    messages = normalize_messages(incoming["messages"])
    if messages.nil? || messages.empty? || messages.none? { |item| item["role"] == "user" }
      res.status = 400
      res.body = JSON.generate("error" => "대화 내용이 없습니다.")
      next
    end

    result, error = create_reply(messages, incoming["easy"] == true)
    if error
      res.status = 502
      res.body = JSON.generate("error" => error)
    else
      res.body = JSON.generate(result)
    end
    next
  end

  if req.request_method == "GET"
    name = req.path == "/" ? "index.html" : req.path.sub(%r{\A/}, "")
    if %w[index.html words.html].include?(name)
      file = File.join(ROOT, name)
      unless File.file?(file)
        res.status = 404
        res["Content-Type"] = "text/plain; charset=utf-8"
        res.body = "#{name} not found"
        next
      end
      res["Content-Type"] = "text/html; charset=utf-8"
      res.body = File.binread(file)
      next
    end
  end

  res.status = 404
  res["Content-Type"] = "text/plain; charset=utf-8"
  res.body = "not found"
end

trap("INT") { server.shutdown }
puts "영어 대화 서버: http://127.0.0.1:#{PORT}"
server.start
