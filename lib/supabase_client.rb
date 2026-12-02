# frozen_string_literal: true

require "json"
require "net/http"
require "securerandom"
require "time"
require "uri"

# 서버 전용 Supabase 연결.
# 브라우저에는 Project URL과 Publishable key를 보내지 않습니다.
# Secret key(sb_secret_)와 service_role 키는 읽지 않습니다.
module SupabaseClient
  ROOT = File.expand_path("..", __dir__)
  UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i

  module_function

  def env_map
    path = File.join(ROOT, ".env")
    values = {}
    return values unless File.file?(path)

    File.readlines(path, encoding: "UTF-8").each do |line|
      raw = line.strip
      next if raw.empty? || raw.start_with?("#")

      name, value = if raw.include?("=")
        raw.split("=", 2)
      else
        raw.split(/\s+/, 2)
      end
      next unless name && value

      cleaned = value.strip.gsub(/\A["']|["']\z/, "")
      next if cleaned.empty?

      values[name.strip] = cleaned
    end
    values
  end

  def env_value(wanted)
    env_map.each do |key, value|
      return value if key.casecmp?(wanted)
    end
    nil
  end

  def url
    env_value("SUPABASE_URL")
  end

  def secret_key?(key)
    value = key.to_s
    value.start_with?("sb_secret_") || value.include?("service_role")
  end

  def anon_key
    key = env_value("SUPABASE_PUBLISHABLE_KEY")
    key = env_value("SUPABASE_ANON_KEY") if key.to_s.empty?
    return nil if secret_key?(key)

    key
  end

  def configured?
    !url.to_s.empty? && !anon_key.to_s.empty?
  end

  def request(method, path, payload = nil, prefer = "return=representation", access_token = nil)
    return [503, '{"error":"supabase not configured"}'] unless configured?

    uri = URI("#{url.to_s.chomp("/")}/rest/v1/#{path}")
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 8
    http.read_timeout = 15
    klass = {
      "GET" => Net::HTTP::Get,
      "POST" => Net::HTTP::Post,
      "PUT" => Net::HTTP::Put,
      "PATCH" => Net::HTTP::Patch,
      "DELETE" => Net::HTTP::Delete
    }.fetch(method)
    req = klass.new(uri)
    req["apikey"] = anon_key
    req["Authorization"] = "Bearer #{access_token.to_s.empty? ? anon_key : access_token}"
    req["Content-Type"] = "application/json"
    req["Accept-Encoding"] = "identity"
    req["Prefer"] = prefer if prefer
    req.body = JSON.generate(payload) unless payload.nil?
    response = http.request(req)
    [response.code.to_i, response.body.to_s]
  rescue StandardError
    [503, '{"error":"supabase request failed"}']
  end

  def parse_json(body)
    JSON.parse(body)
  rescue JSON::ParserError
    nil
  end

  def valid_uuid?(value)
    value.to_s.match?(UUID_RE)
  end

  def ready?
    return false unless configured?

    status, = request("GET", "conversations?select=id&limit=1", nil, "")
    status == 200
  end

  def ensure_conversation(conversation_id, user_id, access_token)
    if valid_uuid?(conversation_id)
      status, body = request(
        "GET",
        "conversations?id=eq.#{conversation_id}&user_id=eq.#{user_id}&select=id",
        nil,
        "",
        access_token
      )
      rows = parse_json(body)
      return conversation_id if status == 200 && rows.is_a?(Array) && rows.any?
    end

    cid = SecureRandom.uuid
    status, = request(
      "POST",
      "conversations",
      { "id" => cid, "user_id" => user_id },
      "return=minimal",
      access_token
    )
    cid if status.between?(200, 299)
  rescue StandardError
    nil
  end

  def save_chat_turn(conversation_id, user_text, reply, tip, user_id, access_token)
    return nil if user_id.to_s.empty? || access_token.to_s.empty?

    cid = ensure_conversation(conversation_id, user_id, access_token)
    return nil unless cid

    now = Time.now.utc.iso8601
    request("PATCH", "conversations?id=eq.#{cid}", { "updated_at" => now }, "return=minimal", access_token)
    status, = request(
      "POST",
      "messages",
      [
        { "conversation_id" => cid, "role" => "user", "content" => user_text, "tip" => "" },
        { "conversation_id" => cid, "role" => "assistant", "content" => reply, "tip" => tip.to_s }
      ],
      "return=minimal",
      access_token
    )
    status.between?(200, 299) ? cid : nil
  rescue StandardError
    nil
  end

  def message_rows(rows)
    messages = []
    Array(rows).each do |item|
      next unless item.is_a?(Hash)

      role = item["role"].to_s
      content = item["content"].to_s.strip
      next unless %w[user assistant].include?(role)
      next if content.empty?

      messages << { "role" => role, "content" => content, "tip" => item["tip"].to_s.strip }
    end
    messages
  end

  def load_user_conversation(user_id, access_token, conversation_id)
    return [nil, "로그인한 뒤 대화를 볼 수 있습니다."] if user_id.to_s.empty? || access_token.to_s.empty?
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?

    cid = nil
    if valid_uuid?(conversation_id)
      status, body = request(
        "GET",
        "conversations?id=eq.#{conversation_id}&user_id=eq.#{user_id}&select=id",
        nil,
        "",
        access_token
      )
      rows = parse_json(body)
      cid = conversation_id if status == 200 && rows.is_a?(Array) && rows.any?
    end

    if cid.nil?
      status, body = request(
        "GET",
        "conversations?user_id=eq.#{user_id}&select=id&order=updated_at.desc&limit=1",
        nil,
        "",
        access_token
      )
      rows = parse_json(body)
      return [nil, "저장된 대화를 불러오지 못했습니다."] unless status == 200 && rows.is_a?(Array)
      cid = rows.first["id"] if rows.first.is_a?(Hash)
    end

    return [{ "messages" => [], "conversation_id" => nil, "empty" => true }, nil] if cid.to_s.empty?

    status, body = request(
      "GET",
      "messages?conversation_id=eq.#{cid}&select=role,content,tip,created_at&order=created_at.asc",
      nil,
      "",
      access_token
    )
    rows = parse_json(body)
    return [nil, "저장된 대화를 불러오지 못했습니다."] unless status == 200 && rows.is_a?(Array)

    messages = message_rows(rows)
    [{ "messages" => messages, "conversation_id" => cid, "empty" => messages.empty? }, nil]
  end

  def load_user_words(user_id, access_token)
    return [nil, "로그인한 뒤 학습 기록을 볼 수 있습니다."] if user_id.to_s.empty? || access_token.to_s.empty?
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?

    settings_status, settings_body = request(
      "GET",
      "study_settings?user_id=eq.#{user_id}&select=voice,mix,deck,mode",
      nil,
      "",
      access_token
    )
    custom_status, custom_body = request(
      "GET",
      "custom_words?user_id=eq.#{user_id}&select=client_id,en,ko,pos,example,ko_example,created_at&order=created_at.asc",
      nil,
      "",
      access_token
    )
    known_status, known_body = request(
      "GET",
      "known_words?user_id=eq.#{user_id}&select=word_id,known_at&order=known_at.desc",
      nil,
      "",
      access_token
    )
    settings_rows = parse_json(settings_body)
    custom_rows = parse_json(custom_body)
    known_rows = parse_json(known_body)
    unless settings_status == 200 && custom_status == 200 && known_status == 200 &&
        settings_rows.is_a?(Array) && custom_rows.is_a?(Array) && known_rows.is_a?(Array)
      return [nil, "저장된 학습 기록을 불러오지 못했습니다."]
    end

    settings = settings_rows.first.is_a?(Hash) ? settings_rows.first : {}
    custom = []
    custom_rows.each do |item|
      next unless item.is_a?(Hash)

      custom << {
        "id" => item["client_id"].to_s,
        "deck" => "mine",
        "en" => item["en"].to_s,
        "ko" => item["ko"].to_s,
        "pos" => item["pos"].to_s,
        "example" => item["example"].to_s,
        "koExample" => item["ko_example"].to_s
      }
    end
    known = {}
    known_rows.each do |item|
      next unless item.is_a?(Hash)

      word_id = item["word_id"].to_s
      next if word_id.empty?

      known[word_id] = begin
        Time.parse(item["known_at"].to_s).to_i * 1000
      rescue ArgumentError
        (Time.now.to_f * 1000).to_i
      end
    end
    found = settings_rows.any? || custom.any? || known.any?
    [
      {
        "found" => found,
        "known" => known,
        "custom" => custom,
        "voice" => settings["voice"] == true,
        "mix" => settings["mix"] == true,
        "deck" => settings["deck"].to_s,
        "mode" => settings["mode"].to_s
      },
      nil
    ]
  end

  def save_user_words(user_id, access_token, payload)
    return [nil, "로그인한 뒤 학습 기록을 저장할 수 있습니다."] if user_id.to_s.empty? || access_token.to_s.empty?
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?

    settings = {
      "user_id" => user_id,
      "voice" => payload["voice"] == true,
      "mix" => payload["mix"] == true,
      "deck" => payload["deck"].to_s[0, 40],
      "mode" => payload["mode"].to_s[0, 20],
      "updated_at" => Time.now.utc.iso8601
    }
    status, = request(
      "POST",
      "study_settings?on_conflict=user_id",
      settings,
      "return=minimal,resolution=merge-duplicates",
      access_token
    )
    return [nil, "학습 설정을 저장하지 못했습니다."] unless status.between?(200, 299)

    custom_rows = []
    Array(payload["custom"]).first(100).each do |item|
      next unless item.is_a?(Hash)

      client_id = item["id"].to_s.strip[0, 80]
      en = item["en"].to_s.strip
      ko = item["ko"].to_s.strip
      next if client_id.empty? || en.empty? || ko.empty?

      custom_rows << {
        "user_id" => user_id,
        "client_id" => client_id,
        "en" => en,
        "ko" => ko,
        "pos" => item["pos"].to_s[0, 40],
        "example" => item["example"].to_s[0, 300],
        "ko_example" => item["koExample"].to_s[0, 300]
      }
    end
    known_rows = []
    if payload["known"].is_a?(Hash)
      payload["known"].each do |word_id, stamp|
        id = word_id.to_s.strip[0, 80]
        next if id.empty?

        ms = stamp.to_i
        ms = (Time.now.to_f * 1000).to_i if ms <= 0
        known_rows << {
          "user_id" => user_id,
          "word_id" => id,
          "known_at" => Time.at(ms / 1000.0).utc.iso8601(3)
        }
      end
    end

    status, = request("DELETE", "custom_words?user_id=eq.#{user_id}", nil, "return=minimal", access_token)
    return [nil, "내 단어를 저장하지 못했습니다."] unless status.between?(200, 299)
    if custom_rows.any?
      status, = request("POST", "custom_words", custom_rows, "return=minimal", access_token)
      return [nil, "내 단어를 저장하지 못했습니다."] unless status.between?(200, 299)
    end

    status, = request("DELETE", "known_words?user_id=eq.#{user_id}", nil, "return=minimal", access_token)
    return [nil, "외운 단어를 저장하지 못했습니다."] unless status.between?(200, 299)
    if known_rows.any?
      status, = request("POST", "known_words", known_rows, "return=minimal", access_token)
      return [nil, "외운 단어를 저장하지 못했습니다."] unless status.between?(200, 299)
    end

    load_user_words(user_id, access_token)
  rescue StandardError
    [nil, "Supabase에 연결하지 못했습니다."]
  end

  def load_conversation(conversation_id)
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?
    return [nil, "대화 번호가 올바르지 않습니다."] unless valid_uuid?(conversation_id)

    status, body = request(
      "GET",
      "messages?conversation_id=eq.#{conversation_id}&select=role,content,tip,created_at&order=created_at.asc",
      nil,
      ""
    )
    rows = parse_json(body)
    unless status == 200 && rows.is_a?(Array)
      return [nil, "Supabase에서 대화를 읽지 못했습니다. SQL을 실행했는지 확인해 주세요."]
    end

    messages = []
    rows.each do |item|
      next unless item.is_a?(Hash)

      role = item["role"].to_s
      content = item["content"].to_s.strip
      next unless %w[user assistant].include?(role)
      next if content.empty?

      messages << { "role" => role, "content" => content, "tip" => item["tip"].to_s.strip }
    end
    [{ "messages" => messages }, nil]
  end

  def load_word_save(device_id)
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?
    return [nil, "기기 번호가 없습니다."] if device_id.to_s.strip.empty?

    encoded = URI.encode_www_form_component(device_id.to_s[0, 80])
    status, body = request(
      "GET",
      "word_saves?id=eq.#{encoded}&select=id,known,custom,voice,mix,deck,mode",
      nil,
      ""
    )
    rows = parse_json(body)
    unless status == 200 && rows.is_a?(Array)
      return [nil, "Supabase에서 단어를 읽지 못했습니다. SQL을 실행했는지 확인해 주세요."]
    end

    row = rows.first
    return [{ "found" => false }, nil] unless row.is_a?(Hash)

    [
      {
        "found" => true,
        "known" => row["known"].is_a?(Hash) ? row["known"] : {},
        "custom" => row["custom"].is_a?(Array) ? row["custom"] : [],
        "voice" => row["voice"] == true,
        "mix" => row["mix"] == true,
        "deck" => row["deck"].to_s,
        "mode" => row["mode"].to_s
      },
      nil
    ]
  end

  def save_word_save(payload)
    return [nil, "Supabase가 설정되지 않았습니다. .env에 URL과 키를 넣어 주세요."] unless configured?

    device_id = payload["id"].to_s.strip[0, 80]
    return [nil, "기기 번호가 없습니다."] if device_id.empty?

    body = {
      "id" => device_id,
      "known" => payload["known"].is_a?(Hash) ? payload["known"] : {},
      "custom" => payload["custom"].is_a?(Array) ? payload["custom"].first(100) : [],
      "voice" => payload["voice"] == true,
      "mix" => payload["mix"] == true,
      "deck" => payload["deck"].to_s[0, 40],
      "mode" => payload["mode"].to_s[0, 20],
      "updated_at" => Time.now.utc.iso8601
    }
    status, = request(
      "POST",
      "word_saves",
      body,
      "return=minimal,resolution=merge-duplicates"
    )
    return [{ "ok" => true }, nil] if status.between?(200, 299)

    [nil, "Supabase에 단어를 저장하지 못했습니다. SQL을 실행했는지 확인해 주세요."]
  rescue StandardError
    [nil, "Supabase에 연결하지 못했습니다."]
  end

  def auth_request(method, path, payload = nil, access_token = nil)
    return [503, '{"error":"supabase not configured"}'] unless configured?

    uri = URI("#{url.to_s.chomp("/")}/auth/v1/#{path}")
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 8
    http.read_timeout = 15
    klass = {
      "GET" => Net::HTTP::Get,
      "POST" => Net::HTTP::Post
    }.fetch(method)
    req = klass.new(uri)
    req["apikey"] = anon_key
    req["Authorization"] = "Bearer #{access_token.to_s.empty? ? anon_key : access_token}"
    req["Content-Type"] = "application/json"
    req["Accept-Encoding"] = "identity"
    req.body = JSON.generate(payload) unless payload.nil?
    response = http.request(req)
    [response.code.to_i, response.body.to_s]
  rescue StandardError
    [503, '{"error":"supabase auth failed"}']
  end

  def auth_user(parsed)
    return nil unless parsed.is_a?(Hash)

    user = parsed["user"].is_a?(Hash) ? parsed["user"] : parsed
    email = user["email"].to_s.strip
    return nil if email.empty?

    confirmed = if user.key?("email_confirmed_at") || user.key?("confirmed_at")
      !user["email_confirmed_at"].to_s.empty? || !user["confirmed_at"].to_s.empty?
    else
      true
    end
    {
      "id" => user["id"].to_s,
      "email" => email,
      "confirmed" => confirmed
    }
  end

  def auth_session(parsed)
    return nil unless parsed.is_a?(Hash)
    return parsed if parsed["access_token"]
    return parsed["session"] if parsed["session"].is_a?(Hash) && parsed["session"]["access_token"]

    nil
  end

  def public_session(parsed)
    session = auth_session(parsed)
    user = auth_user(parsed) || (session ? auth_user(session) : nil)
    return nil unless session && user

    {
      "access_token" => session["access_token"].to_s,
      "refresh_token" => session["refresh_token"].to_s,
      "expires_in" => session["expires_in"].to_i,
      "user" => user
    }
  end

  def auth_message(status, parsed, password)
    text = ""
    if parsed.is_a?(Hash)
      [parsed["msg"], parsed["error_description"], parsed["message"]].each do |item|
        next unless item.is_a?(String) && !item.empty?

        text = item
        break
      end
    end
    text = text.gsub(password.to_s, "") unless password.to_s.empty?
    down = text.downcase
    return "이메일 인증이 필요합니다. 메일함의 인증 링크를 누른 뒤 다시 로그인해 주세요." if down.include?("confirm")
    return "이미 가입된 이메일입니다. 로그인해 주세요." if down.include?("already")
    return "비밀번호는 6자 이상이어야 합니다." if down.include?("password")
    return "이메일 또는 비밀번호가 올바르지 않습니다." if [400, 401, 422].include?(status)

    "Supabase 인증에 연결하지 못했습니다."
  end

  def sign_up(email, password)
    status, body = auth_request("POST", "signup", { "email" => email, "password" => password })
    parsed = parse_json(body)
    session = public_session(parsed)
    user = auth_user(parsed) || (session ? session["user"] : nil)
    if status.between?(200, 299) && (session || user)
      notice = if session && user["confirmed"]
        ""
      else
        "가입 메일을 보냈습니다. 메일함의 인증 링크를 누른 뒤 로그인해 주세요."
      end
      return [{ "user" => user, "session" => session, "notice" => notice }, nil]
    end

    [nil, auth_message(status, parsed, password)]
  end

  def sign_in(email, password)
    status, body = auth_request(
      "POST",
      "token?grant_type=password",
      { "email" => email, "password" => password }
    )
    parsed = parse_json(body)
    session = public_session(parsed)
    return [{ "user" => session["user"], "session" => session, "notice" => "" }, nil] if status.between?(200, 299) && session

    [nil, auth_message(status, parsed, password)]
  end

  def sign_out(access_token)
    auth_request("POST", "logout", {}, access_token) unless access_token.to_s.empty?
    true
  end

  def fetch_user(access_token)
    return nil if access_token.to_s.empty?

    status, body = auth_request("GET", "user", nil, access_token)
    return nil unless status == 200

    auth_user(parse_json(body))
  end

  def refresh_session(refresh_token)
    return nil if refresh_token.to_s.empty?

    status, body = auth_request(
      "POST",
      "token?grant_type=refresh_token",
      { "refresh_token" => refresh_token }
    )
    return nil unless status.between?(200, 299)

    public_session(parse_json(body))
  end
end
