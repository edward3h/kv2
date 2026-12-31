/* (C) Edward Harman and contributors 2022-2026 */
package org.ethelred.kv2.data;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import io.avaje.config.Configuration;
import io.avaje.inject.Bean;
import io.avaje.inject.Factory;
import jakarta.inject.Named;
import javax.sql.DataSource;

@Factory
public class DataSourceFactory {
    @Bean
    @SuppressWarnings("nullness")
    public DataSourceConfig dataSourceConfig(Configuration config) {
        record Impl(String url, String driverClassName, String username, String password) implements DataSourceConfig {}
        return new Impl(
                config.get("datasource.url"),
                config.get("datasource.driverClassName", "com.mysql.cj.jdbc.Driver"),
                config.getOptional("datasource.username").orElse(null),
                config.get("datasource.password", ""));
    }

    @Bean
    @Named("default")
    public DataSource dataSource(DataSourceConfig config) {
        var hikari = new HikariConfig();
        hikari.setJdbcUrl(config.url());
        hikari.setDriverClassName(config.driverClassName());
        var username = config.username();
        if (username != null) {
            hikari.setUsername(username);
            hikari.setPassword(config.password());
        }
        return new HikariDataSource(hikari);
    }
}
