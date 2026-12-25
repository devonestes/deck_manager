defmodule DoppelgangWeb.PasswordTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  setup do
    on_exit(fn -> System.delete_env("TABLE_PASSWORD") end)
  end

  defp get(headers \\ []) do
    conn = Enum.reduce(headers, conn(:get, "/"), fn {k, v}, c -> put_req_header(c, k, v) end)
    DoppelgangWeb.Endpoint.call(conn, [])
  end

  test "with a password set, a page opens only with it" do
    assert get().status == 200
    System.put_env("TABLE_PASSWORD", "a secret")
    assert get().status == 401
    assert get([{"authorization", Plug.BasicAuth.encode_basic_auth("me", "wrong")}]).status == 401

    assert get([{"authorization", Plug.BasicAuth.encode_basic_auth("me", "a secret")}]).status ==
             200
  end
end
