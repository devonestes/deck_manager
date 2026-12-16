# Games the tests play are recorded here, not among the table's real games.
System.put_env("RECORD_DIR", Path.join(System.tmp_dir!(), "doppelgang_web_test_games"))
ExUnit.start()
