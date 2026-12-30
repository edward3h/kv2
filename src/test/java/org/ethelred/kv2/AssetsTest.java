/* (C) Edward Harman and contributors 2026 */
package org.ethelred.kv2;

import static org.junit.jupiter.api.Assertions.assertTrue;

import io.avaje.config.Config;
import org.junit.jupiter.api.Test;

class AssetsTest {

    @Test
    void everyConfiguredAssetExists() {
        check("assets.styles", ".css");
        check("assets.scripts", ".js");
    }

    private void check(String key, String extension) {
        var loader = ClassLoader.getSystemClassLoader();
        for (var name : Config.list().of(key)) {
            var found = loader.getResource("assets/" + name + extension) != null
                    || loader.getResource("META-INF/resources/webjars/" + name + extension) != null;
            assertTrue(found, key + " entry not on the classpath: " + name);
        }
    }
}
