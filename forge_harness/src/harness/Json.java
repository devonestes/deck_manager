package harness;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

final class Json {
    private Json() {}

    static JsonObject ok() {
        JsonObject o = new JsonObject();
        o.addProperty("ok", true);
        return o;
    }

    static JsonObject error(String msg) {
        JsonObject o = new JsonObject();
        o.addProperty("ok", false);
        o.addProperty("error", msg);
        return o;
    }

    static String str(JsonObject o, String key, String dflt) {
        JsonElement e = o == null ? null : o.get(key);
        return e == null || e.isJsonNull() ? dflt : e.getAsString();
    }

    static int integer(JsonObject o, String key, int dflt) {
        JsonElement e = o.get(key);
        return e == null || e.isJsonNull() ? dflt : e.getAsInt();
    }

    static boolean bool(JsonObject o, String key, boolean dflt) {
        JsonElement e = o.get(key);
        return e == null || e.isJsonNull() ? dflt : e.getAsBoolean();
    }
}
