/* (C) Edward Harman and contributors 2022-2026 */
package org.ethelred.kv2;

import io.avaje.config.Config;
import java.sql.SQLException;
import liquibase.exception.LiquibaseException;
import org.ethelred.kv2.migrate.Migrate;
import org.jspecify.annotations.Nullable;
import org.junit.jupiter.api.extension.BeforeAllCallback;
import org.junit.jupiter.api.extension.ExtensionContext;
import org.testcontainers.containers.MySQLContainer;

public class MySQLContainerExtension
        implements BeforeAllCallback, ExtensionContext.Store.CloseableResource, AutoCloseable {

    private static final String STORE_KEY = "MySQLContainerExtension";
    private @Nullable MySQLContainer<?> container;

    @Override
    public void beforeAll(ExtensionContext context) {
        var store = context.getRoot().getStore(ExtensionContext.Namespace.GLOBAL);
        if (store.get(STORE_KEY) == null) {
            var mysql = new MySQLContainer<>("mysql:8")
                    .withDatabaseName("db")
                    .withUsername("kv2")
                    .withPassword("12345")
                    .withConfigurationOverride("data/mysql-conf");
            container = mysql;
            mysql.start();
            try {
                Migrate.run(mysql.getJdbcUrl(), mysql.getUsername(), mysql.getPassword());
            } catch (SQLException | LiquibaseException e) {
                throw new IllegalStateException("Test database migration failed", e);
            }
            Config.setProperty(
                    "datasource.url", mysql.getJdbcUrl() + "?allowLoadLocalInfile=true&allowUrlInLocalInfile=true");
            store.put(STORE_KEY, this);
        }
    }

    @Override
    public void close() {
        if (container != null && container.isRunning()) {
            container.stop();
        }
    }
}
