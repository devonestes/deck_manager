package harness;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import forge.StaticData;
import forge.card.CardEdition;

/** Finds Forge token scripts (res/tokenscripts) by the token's name, e.g. "Food" -> c_a_food_sac. */
final class Tokens {
    private Tokens() {}

    private static Map<String, List<String>> byName;

    static String displayName(String forgeName) {
        return forgeName.endsWith(" Token") ? forgeName.substring(0, forgeName.length() - " Token".length()) : forgeName;
    }

    private static synchronized Map<String, List<String>> index() {
        if (byName != null) return byName;
        byName = new HashMap<>();
        try (DirectoryStream<Path> dir = Files.newDirectoryStream(Path.of("res", "tokenscripts"), "*.txt")) {
            for (Path f : dir) {
                for (String line : Files.readAllLines(f, StandardCharsets.UTF_8)) {
                    if (line.startsWith("Name:")) {
                        String script = f.getFileName().toString().replaceFirst("\\.txt$", "");
                        byName.computeIfAbsent(displayName(line.substring(5).trim()).toLowerCase(), k -> new ArrayList<>()).add(script);
                        break;
                    }
                }
            }
        } catch (IOException e) {
            throw new RuntimeException("can't read res/tokenscripts", e);
        }
        for (List<String> l : byName.values()) l.sort((a, b) -> a.length() != b.length() ? a.length() - b.length() : a.compareTo(b));
        return byName;
    }

    static boolean inSet(String script, String setCode) {
        CardEdition ed = StaticData.instance().getEditions().get(setCode);
        return ed != null && ed.getTokens().containsKey(script);
    }

    /** The token script for a token name, preferring one printed in setCode; null if there is none. */
    static String script(String name, String setCode) {
        List<String> cands = index().get(displayName(name).toLowerCase());
        if (cands == null || cands.isEmpty()) return null;
        if (setCode != null) {
            for (String s : cands) {
                if (inSet(s, setCode)) return s;
            }
        }
        return cands.get(0);
    }
}
