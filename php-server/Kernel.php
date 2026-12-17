<?php

declare(strict_types=1);

use Symfony\Bundle\FrameworkBundle\Kernel\MicroKernelTrait;
use Symfony\Component\DependencyInjection\Loader\Configurator\ContainerConfigurator;
use Symfony\Component\HttpKernel\Kernel as BaseKernel;

use function Symfony\Component\DependencyInjection\Loader\Configurator\env;

final class Kernel extends BaseKernel
{
    use MicroKernelTrait;

    public function getCacheDir(): string
    {
        return '/tmp/grpc-demo/cache/'.$this->environment;
    }

    public function getLogDir(): string
    {
        return '/tmp/grpc-demo/log';
    }

    private function configureContainer(ContainerConfigurator $container): void
    {
        $container->extension('framework', ['secret' => 'grpc-demo']);
        $services = $container->services()->defaults()->autowire()->autoconfigure();
        $services->set(PDO::class, PDO::class)->args([env('DATABASE_DSN')])->public();
        $services->set(TaskService::class, TaskService::class);
        $services->set(CallCounter::class, CallCounter::class);
        $services->set(GrpcAdapter::class, GrpcAdapter::class)->public();
    }
}
